"""
Rebuilds a point cloud from a recorded .frames file, either with ARKit's
poses as is or after lining the frames up with ICP, and saves it as a .scan
so measure_scan.py and the app's viewer can read it.

    python3 tools/rebuild_scan.py scans/X.frames out.scan
    python3 tools/rebuild_scan.py scans/X.frames out.scan --icp
    python3 tools/rebuild_scan.py --test

Frame file layout is in FrameRecorder.swift.
"""

import sys
import numpy as np
from scipy.spatial import cKDTree
from scipy.spatial.transform import Rotation

# same filters as the live scan in ARScanView.swift
MIN_DISTANCE, MAX_DISTANCE = 0.15, 0.8
HIGH = 2  # ARConfidenceLevel.high
# keep medium too. was high only since 11/5, but thin parts (the chair spokes)
# only ever come back medium, so high only erased them
MIN_CONF = 1
VOXEL = 0.005  # 5mm, same grid size as the live dedupe
# skip this many pixels around the edge of the depth map. readings out there
# are the least accurate and made a haze seeping past corners. the live scan
# never had it since the brush only keeps the middle of the screen
BORDER = 12

# ICP settings, guesses to tune
MATCH_DISTANCE = 0.03  # pairs farther apart than 3cm don't count as a match
MODEL_EVERY = 10       # rebuild the model to line up against every 10 frames


def load_frames(path):
    raw = np.fromfile(path, dtype=np.uint8)
    w, h = np.frombuffer(raw[100:108].tobytes(), "<u4")
    size = 108 + int(w) * int(h) * 5
    chunks = raw.reshape(-1, size)
    n = len(chunks)
    # matrices were saved column by column, so after reshaping each row is a
    # column. transpose flips them back to normal rows
    poses = chunks[:, :64].copy().view("<f4").reshape(n, 4, 4).transpose(0, 2, 1)
    K = chunks[:, 64:100].copy().view("<f4").reshape(n, 3, 3).transpose(0, 2, 1)
    depth = chunks[:, 108:108 + w * h * 4].copy().view("<f4").reshape(n, h, w)
    conf = chunks[:, 108 + w * h * 4:].reshape(n, h, w)
    return poses.astype(np.float64), K.astype(np.float64), depth, conf


def load_colors(path):
    """The color image for each keyframe from a .color file, as height x
    width x 3 arrays (RGB, 0-255). Layout is in FrameRecorder.swift: per
    keyframe a 4 byte length, then that many bytes of JPEG."""
    import io
    from PIL import Image
    raw = open(path, "rb").read()
    images, at = [], 0
    while at + 4 <= len(raw):
        n = int(np.frombuffer(raw[at:at + 4], "<u4")[0])
        # last one got cut off if the app died mid write, leave it off
        if at + 4 + n > len(raw):
            break
        images.append(np.asarray(Image.open(io.BytesIO(raw[at + 4:at + 4 + n])).convert("RGB")))
        at += 4 + n
    return images


def camera_points(depth, conf, K, stride=1):
    # same unprojection as ARScanView: middle of the pixel, times depth,
    # then flip y and z from image style to ARKit's camera space
    h, w = depth.shape
    d = depth[::stride, ::stride]
    keep = (conf[::stride, ::stride] >= MIN_CONF) & (d >= MIN_DISTANCE) & (d <= MAX_DISTANCE)
    rows, cols = np.mgrid[0:h:stride, 0:w:stride]
    keep &= (cols >= BORDER) & (cols < w - BORDER) & (rows >= BORDER) & (rows < h - BORDER)
    ys, xs = np.nonzero(keep)
    pixels = np.stack([xs * stride + 0.5, ys * stride + 0.5, np.ones(len(xs))])
    cam = (np.linalg.inv(K) @ pixels * d[keep]).T
    cam[:, 1:] *= -1
    return cam


def to_world(T, points):
    return points @ T[:3, :3].T + T[:3, 3]


def voxel_average(points, size=VOXEL):
    # every point lands in a 5mm cube, and each cube becomes the average of
    # the points in it. squash the 3 cube numbers into one so np.unique is fast
    cube = np.floor(points / size).astype(np.int64) + (1 << 20)
    key = (cube[:, 0] << 42) | (cube[:, 1] << 21) | cube[:, 2]
    _, which, counts = np.unique(key, return_inverse=True, return_counts=True)
    sums = np.zeros((len(counts), 3))
    np.add.at(sums, which, points)
    return sums / counts[:, None]


def normals(points, tree, k=12):
    # same SVD idea as the plane fit in measure_scan.py, but on just the 12
    # nearest points around each point: the direction they spread out the
    # least in is the way the surface faces there
    _, idx = tree.query(points, k=k)
    near = points[idx] - points[idx].mean(axis=1, keepdims=True)
    cov = np.einsum("nki,nkj->nij", near, near)
    return np.linalg.eigh(cov)[1][:, :, 0]


def icp(src, T, tree, model, model_normals, rounds=20):
    """Nudges pose T until the frame's points src sit on the model's surface.
    Point to plane: each point only gets pulled straight toward the surface
    it matched, not toward one exact model point."""
    for _ in range(rounds):
        p = to_world(T, src)
        dist, idx = tree.query(p, distance_upper_bound=MATCH_DISTANCE)
        ok = np.isfinite(dist)
        if ok.sum() < 100:
            break
        p, q, n = p[ok], model[idx[ok]], model_normals[idx[ok]]
        center = p.mean(axis=0)

        # how far each point is off its matched surface, along that surface's normal
        off = np.einsum("ij,ij->i", p - q, n)
        # a tiny turn w around center plus a slide t changes that by
        # w·((p - center) × n) + t·n. only turning around up (y) is allowed,
        # ARKit gets "down" exactly from the motion sensors and letting ICP
        # tip frames tilted the whole scan 2.6° on fan4. so w = (0, wy, 0)
        # and the unknowns are wy plus the 3 slides. find the ones that make
        # every point's offset as close to zero as possible (least squares)
        A = np.hstack([np.cross(p - center, n)[:, 1:2], n])
        H = A.T @ A
        # a little extra on the diagonal so directions the surface can't pin
        # down (sliding along a flat wall) stay put instead of going wild
        H += 1e-6 * len(p) * np.eye(4)
        x = np.linalg.solve(H, -A.T @ off)

        step = np.eye(4)
        R = Rotation.from_rotvec([0, x[0], 0]).as_matrix()
        step[:3, :3] = R
        step[:3, 3] = center - R @ center + x[1:]
        T = step @ T
        if np.linalg.norm(x) < 1e-6:
            break
    return T


def balanced_points(depth, conf, K, per_direction=150):
    """Points for ICP picked so every direction the surfaces face gets about
    the same say (normal-space sampling, Rusinkiewicz and Levoy 2001). The
    floor is most of every frame, so without this ICP lined up the floor and
    let the object slip. Which way each point faces comes from its neighbors
    2 pixels over, same as BalancedPoints in Frames.swift."""
    h, w = depth.shape
    ok = (conf >= MIN_CONF) & (depth >= MIN_DISTANCE) & (depth <= MAX_DISTANCE)
    rows, cols = np.mgrid[0:h, 0:w]
    ok &= (cols >= BORDER) & (cols < w - BORDER) & (rows >= BORDER) & (rows < h - BORDER)
    pix = np.stack([cols + 0.5, rows + 0.5, np.ones_like(depth)], -1)
    cam = (pix @ np.linalg.inv(K).T) * depth[..., None]
    cam[..., 1:] *= -1
    ys, xs = np.mgrid[2:h - 2:2, 2:w - 2:2]
    d = depth[ys, xs]
    good = ok[ys, xs] & ok[ys, xs - 2] & ok[ys, xs + 2] & ok[ys - 2, xs] & ok[ys + 2, xs]
    for dy, dx in [(0, -2), (0, 2), (-2, 0), (2, 0)]:
        good &= np.abs(depth[ys + dy, xs + dx] - d) < 0.03
    ys, xs = ys[good], xs[good]
    p = cam[ys, xs]
    nrm = np.cross(cam[ys, xs + 2] - cam[ys, xs - 2], cam[ys + 2, xs] - cam[ys - 2, xs])
    nrm /= np.linalg.norm(nrm, axis=1, keepdims=True)
    nrm *= np.sign(np.einsum("ij,ij->i", nrm, -p))[:, None]  # face the camera
    key = np.round(nrm * 2).astype(int) @ np.array([100, 10, 1])
    picked = []
    for k in np.unique(key):
        idx = np.nonzero(key == k)[0]
        if len(idx) > per_direction:
            idx = idx[np.arange(per_direction) * len(idx) // per_direction]
        picked.append(idx)
    return p[np.concatenate(picked)] if picked else p


def line_up(poses, K, depth, conf):
    """Frame to model ICP, the KinectFusion way: line each frame up against
    everything lined up before it, then add it in."""
    fixed = poses.copy()
    keep = np.ones(len(poses), dtype=bool)
    added = []
    tree = None
    for i in range(len(poses)):
        src = camera_points(depth[i], conf[i], K[i], stride=4)
        # start from ARKit's guess every time. tried starting from the last
        # frame's fix instead, but in directions a frame can't see (sliding
        # along a wall), the fixes wandered and piled up to 8cm+ off
        T = poses[i]
        if tree is not None:
            T = icp(balanced_points(depth[i], conf[i], K[i]), T, tree, model, model_normals)
            # if it wants to move this frame's surface more than a match
            # distance, either ICP latched onto the wrong thing or ARKit's
            # guess was way off. can't trust either, so leave the frame out.
            # tried keeping ARKit's pose for these and it put doubling back
            middle = src.mean(axis=0, keepdims=True)
            keep[i] = np.linalg.norm(to_world(T, middle) - to_world(poses[i], middle)) <= MATCH_DISTANCE
        if keep[i]:
            fixed[i] = T
            added.append(to_world(T, src))
        if i % MODEL_EVERY == 0:
            model = voxel_average(np.concatenate(added))
            tree = cKDTree(model)
            model_normals = normals(model, tree)
    print(f"left out {np.sum(~keep)} frames where ICP wanted to move too far")
    return fixed, keep


def rebuild(poses, K, depth, conf):
    pts = [to_world(poses[i], camera_points(depth[i], conf[i], K[i])) for i in range(len(poses))]
    return voxel_average(np.concatenate(pts))


def save_scan(points, path):
    padded = np.zeros((len(points), 4), dtype="<f4")
    padded[:, :3] = points
    padded.tofile(path)


def test():
    # fake room corner: floor + two walls, 1m each way, made of points
    rng = np.random.default_rng(0)
    a, b = rng.uniform(0, 1, (2, 30000))
    zero = np.zeros(30000)
    corner = np.concatenate([np.stack([a, zero, b], 1), np.stack([zero, a, b], 1), np.stack([a, b, zero], 1)])
    tree = cKDTree(corner)
    corner_normals = normals(corner, tree)

    # a frame that's turned 1.5 degrees around up and off by 1.5cm. ICP
    # should find the way back. only around up since that's all it's
    # allowed to turn (ARKit keeps "down" right)
    src = corner[rng.choice(len(corner), 3000)] + rng.normal(0, 0.001, (3000, 3))
    off = np.eye(4)
    off[:3, :3] = Rotation.from_euler("y", 1.5, degrees=True).as_matrix()
    off[:3, 3] = [0.01, -0.005, 0.01]
    T = icp(src, off, tree, corner, corner_normals, rounds=50)
    assert np.abs(T - np.eye(4)).max() < 1e-3, T

    # same thing but the frame only sees one flat wall. ICP can fix the
    # distance off the wall but shouldn't wander sideways along it
    wall = corner[:30000]
    wtree = cKDTree(wall)
    src = wall[rng.choice(len(wall), 3000)]
    off = np.eye(4)
    off[1, 3] = 0.01  # 1cm off the wall (the wall is the y = 0 plane)
    T = icp(src, off, wtree, wall, normals(wall, wtree), rounds=50)
    assert abs(T[1, 3]) < 1e-3 and np.abs(T[[0, 2], 3]).max() < 2e-3, T

    # fake .color file: 2 small JPEGs then a 3rd that got cut off mid write.
    # should get the 2 whole ones back
    import io, os, tempfile
    from PIL import Image
    raw = b""
    for size in [(8, 6), (16, 12), (8, 6)]:
        buf = io.BytesIO()
        Image.new("RGB", size, (200, 50, 10)).save(buf, "JPEG")
        jpeg = buf.getvalue()
        raw += np.uint32(len(jpeg)).tobytes() + jpeg
    path = os.path.join(tempfile.mkdtemp(), "t.color")
    with open(path, "wb") as f:
        f.write(raw[:-10])
    colors = load_colors(path)
    assert [c.shape for c in colors] == [(6, 8, 3), (12, 16, 3)], [c.shape for c in colors]
    assert abs(int(colors[0][3, 4, 0]) - 200) < 10
    print("ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--test"]:
        test()
    elif len(sys.argv) < 3:
        print(__doc__)
    else:
        poses, K, depth, conf = load_frames(sys.argv[1])
        if "--icp" in sys.argv:
            fixed, keep = line_up(poses, K, depth, conf)
            poses, K, depth, conf = fixed[keep], K[keep], depth[keep], conf[keep]
        points = rebuild(poses, K, depth, conf)
        save_scan(points, sys.argv[2])
        print(f"{len(poses)} frames -> {len(points)} points -> {sys.argv[2]}")
