"""
Prints noise and size numbers for saved .scan files, so changes to the
capture code can be compared with real numbers instead of eyeballing.

    python3 tools/measure_scan.py scans/*.scan
    python3 tools/measure_scan.py --planes 3 corner.scan
    python3 tools/measure_scan.py --test

A .scan file is the raw bytes of a [simd_float3] array. Each point is 16
bytes: x, y, z as little endian float32, then 4 bytes of padding.
"""

import sys
import numpy as np

# points farther than this from the fitted plane count as floaters, not fuzz
FLOATER_CUTOFF = 0.02  # 2cm
# size of the squares the plane gets chopped into for patch thickness
PATCH_SIZE = 0.3  # 30cm


def load(path):
    # 4 floats per point, the 4th one is the padding, so drop it
    return np.fromfile(path, dtype="<f4").reshape(-1, 4)[:, :3].astype(np.float64)


def plane_fit(points):
    # best fit plane: center the points, then the direction they spread out
    # the least in (last row of the SVD) is the plane's normal
    center = points.mean(axis=0)
    normal = np.linalg.svd(points - center, full_matrices=False)[2][-1]
    return center, normal


def plane_noise(points):
    center, normal = plane_fit(points)
    dist = np.abs((points - center) @ normal)
    rms_all = np.sqrt(np.mean(dist ** 2))

    # floaters drag the plane and blow up the RMS, so refit on just the
    # points close to it. what's left is how fuzzy the surface itself is
    center, normal = plane_fit(points[dist < FLOATER_CUTOFF])
    dist = np.abs((points - center) @ normal)
    close = dist < FLOATER_CUTOFF
    rms_close = np.sqrt(np.mean(dist[close] ** 2))
    return rms_all, rms_close, 1 - close.mean(), patch_thickness(points[close], center, normal)


def patch_thickness(points, center, normal):
    # chop the plane into 30cm squares and measure how thick each one is on
    # its own. a wall that's a little bent overall still comes out thin here,
    # but two passes that don't line up show up as a thick patch
    up = np.array([0, 1.0, 0]) if abs(normal[1]) < 0.9 else np.array([1.0, 0, 0])
    across = np.cross(normal, up)
    across /= np.linalg.norm(across)
    along = np.cross(normal, across)
    offset = points - center
    cells = np.floor(np.stack([offset @ across, offset @ along], axis=1) / PATCH_SIZE)
    dist = offset @ normal
    _, cell_of_point = np.unique(cells, axis=0, return_inverse=True)
    spreads = [dist[cell_of_point == i].std() for i in range(cell_of_point.max() + 1)
               if (cell_of_point == i).sum() >= 200]
    return np.median(spreads) if spreads else float("nan")


def find_planes(points, count, tries=500):
    # RANSAC: pick 3 random points, make the plane through them, and count
    # how many points sit within 1cm of it. after a few hundred tries the
    # plane with the most points is one of the real surfaces. take its points
    # out and do it again for the next one. biggest surface comes out first
    rng = np.random.default_rng(0)
    left, found = points, []
    for _ in range(count):
        sample = left[rng.choice(len(left), min(len(left), 20000), replace=False)]
        best = 0
        for _ in range(tries):
            a, b, c = sample[rng.choice(len(sample), 3, replace=False)]
            normal = np.cross(b - a, c - a)
            if np.linalg.norm(normal) < 1e-9:
                continue  # 3 points in a line don't make a plane
            normal /= np.linalg.norm(normal)
            hits = np.sum(np.abs((sample - a) @ normal) < 0.01)
            if hits > best:
                best, point, best_normal = hits, a, normal
        on = np.abs((left - point) @ best_normal) < FLOATER_CUTOFF
        found.append(left[on])
        left = left[~on]
    return found


def box_size(points, trim=0.0):
    # ARKit's world y points straight up (gravity), but the box can be turned
    # any way around y. try every turn from 0 to 89 degrees and keep the one
    # with the smallest footprint, that's the one lined up with the box's sides.
    # trim cuts that fraction off each end so a few floaters don't count
    lo, hi = 100 * trim, 100 * (1 - trim)
    height = np.percentile(points[:, 1], hi) - np.percentile(points[:, 1], lo)
    best = None
    for deg in range(90):
        a = np.radians(deg)
        x = points[:, 0] * np.cos(a) - points[:, 2] * np.sin(a)
        z = points[:, 0] * np.sin(a) + points[:, 2] * np.cos(a)
        w = np.percentile(x, hi) - np.percentile(x, lo)
        d = np.percentile(z, hi) - np.percentile(z, lo)
        if best is None or w * d < best[0] * best[1]:
            best = (w, d)
    return sorted(best, reverse=True) + [height]


def report_planes(path, count):
    # for scans with more than one surface, like a room corner
    points = load(path)
    print(path)
    for i, plane in enumerate(find_planes(points, count)):
        _, rms_close, _, thickness = plane_noise(plane)
        normal = plane_fit(plane)[1]
        print(f"  surface {i + 1}: {len(plane)} points, facing {np.round(np.abs(normal), 2)}, "
              f"RMS {rms_close * 1000:.2f} mm, patch thickness {thickness * 1000:.2f} mm")


def report(path):
    points = load(path)
    print(path)
    print(f"  points: {len(points)}")
    if len(points) < 3:
        return
    rms_all, rms_close, floaters, thickness = plane_noise(points)
    print(f"  plane RMS, all points:      {rms_all * 1000:.2f} mm")
    print(f"  plane RMS, within 2cm:      {rms_close * 1000:.2f} mm")
    print(f"  patch thickness (median):   {thickness * 1000:.2f} mm")
    print(f"  floaters (over 2cm off):    {floaters * 100:.1f}%")
    full = box_size(points)
    trimmed = box_size(points, trim=0.01)
    print("  box W x D x H, all points:  " + " x ".join(f"{v * 1000:.0f}" for v in full) + " mm")
    print("  box W x D x H, middle 98%:  " + " x ".join(f"{v * 1000:.0f}" for v in trimmed) + " mm")


def test():
    # fake scans with known answers, saved in the same 16 byte layout
    import os
    import tempfile

    rng = np.random.default_rng(0)

    def save(points, path):
        padded = np.zeros((len(points), 4), dtype="<f4")
        padded[:, :3] = points
        padded.tofile(path)

    with tempfile.TemporaryDirectory() as tmp:
        # tilted 1m wall with 2mm of fuzz and 5% floaters 5-20cm off it
        n = 20000
        u, v = rng.uniform(-0.5, 0.5, n), rng.uniform(-0.5, 0.5, n)
        off = rng.normal(0, 0.002, n)
        floaters = rng.random(n) < 0.05
        off[floaters] = rng.uniform(0.05, 0.2, floaters.sum())
        a, b = np.array([1.0, 0, 1]) / np.sqrt(2), np.array([0, 1.0, 0])
        wall = np.outer(u, a) + np.outer(v, b) + np.outer(off, np.cross(a, b))
        path = os.path.join(tmp, "wall.scan")
        save(wall, path)
        loaded = load(path)
        assert np.allclose(loaded, wall, atol=1e-6)
        _, rms_close, frac, thickness = plane_noise(loaded)
        assert abs(rms_close - 0.002) < 0.0002, rms_close
        assert abs(frac - 0.05) < 0.01, frac
        assert abs(thickness - 0.002) < 0.0003, thickness

        # same wall but a second pass landed 12mm off it. overall RMS can't
        # tell that apart from a bent wall, patch thickness can
        doubled = wall + np.outer(np.where(rng.random(n) < 0.5, 0.012, 0), np.cross(a, b))
        _, _, _, thickness = plane_noise(doubled)
        assert thickness > 0.005, thickness

        # 300 x 200 x 100mm box turned 30 degrees around y
        box = rng.uniform(-0.5, 0.5, (n, 3)) * [0.3, 0.1, 0.2]
        t = np.radians(30)
        x = box[:, 0] * np.cos(t) - box[:, 2] * np.sin(t)
        z = box[:, 0] * np.sin(t) + box[:, 2] * np.cos(t)
        box[:, 0], box[:, 2] = x, z
        w, d, h = box_size(box)
        assert abs(w - 0.3) < 0.003 and abs(d - 0.2) < 0.003 and abs(h - 0.1) < 0.003, (w, d, h)

        # room corner, 3 surfaces at right angles with 2mm of fuzz each.
        # has to find all 3 and measure each one about 2mm thick
        m = 20000
        u, v = rng.uniform(0, 1, (2, m))
        fuzz = rng.normal(0, 0.002, (3, m))
        corner = np.concatenate([np.stack([u, fuzz[0], v], 1),
                                 np.stack([fuzz[1], u, v], 1),
                                 np.stack([u, v, fuzz[2]], 1)])
        planes = find_planes(corner, 3)
        normals = sorted(np.argmax(np.abs(plane_fit(p)[1])) for p in planes)
        assert normals == [0, 1, 2], normals
        for p in planes:
            thickness = plane_noise(p)[3]
            assert abs(thickness - 0.002) < 0.0004, thickness
    print("ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--test"]:
        test()
    elif len(sys.argv) < 2:
        print(__doc__)
    elif sys.argv[1] == "--planes":
        for p in sys.argv[3:]:
            report_planes(p, int(sys.argv[2]))
    else:
        for p in sys.argv[1:]:
            report(p)
