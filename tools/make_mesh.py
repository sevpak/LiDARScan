"""
Turns a recorded .frames file into a mesh with TSDF + marching cubes
(Open3D does both), and saves it as OBJ and STL. Lines the frames up with
ICP first unless --no-icp. Also saves the mesh's corners (vertices) as a
.scan so measure_scan.py --planes and the app's viewer can look at it.

    python3 tools/make_mesh.py scans/X.frames out
    python3 tools/make_mesh.py scans/X.frames out --no-icp
    python3 tools/make_mesh.py --test

makes out.obj, out.stl, out.scan. units are meters.
"""

import sys
import numpy as np
import open3d as o3d
from rebuild_scan import load_frames, line_up, save_scan, MIN_DISTANCE, MAX_DISTANCE, HIGH, MIN_CONF, BORDER

# guesses to tune. smaller cubes = sharper edges but slower and noisier.
# TRUNC is how far in front of / behind the surface a frame gets a vote,
# about 4 cubes is the usual starting point
VOXEL = 0.003  # 3mm
TRUNC = 0.012  # 1.2cm

# ARKit's camera has y up and z pointing back at you, Open3D's has y down
# and z pointing forward (same as the image), so flip y and z between them
FLIP = np.diag([1.0, -1.0, -1.0, 1.0])


def clean_depth(depth, conf):
    # same filters as camera_points in rebuild_scan.py. 0 means "no reading"
    # to Open3D so those pixels get skipped
    d = depth.copy()
    d[(conf < MIN_CONF) | (d < MIN_DISTANCE) | (d > MAX_DISTANCE)] = 0
    d[:BORDER], d[-BORDER:], d[:, :BORDER], d[:, -BORDER:] = 0, 0, 0, 0
    return d


def fuse(poses, K, depth, conf):
    volume = o3d.pipelines.integration.ScalableTSDFVolume(
        voxel_length=VOXEL, sdf_trunc=TRUNC,
        color_type=o3d.pipelines.integration.TSDFVolumeColorType.NoColor)
    h, w = depth.shape[1:]
    blank = o3d.geometry.Image(np.zeros((h, w, 3), dtype=np.uint8))  # it wants a color image even with no color
    for i in range(len(poses)):
        d = o3d.geometry.Image(np.ascontiguousarray(clean_depth(depth[i], conf[i])))
        rgbd = o3d.geometry.RGBDImage.create_from_color_and_depth(
            blank, d, depth_scale=1.0, depth_trunc=MAX_DISTANCE, convert_rgb_to_intensity=False)
        fx, fy, cx, cy = K[i][0, 0], K[i][1, 1], K[i][0, 2], K[i][1, 2]
        # -0.5 since Open3D puts pixel x at x, and we put it at x + 0.5
        # (middle of the pixel), same as the live scan
        intr = o3d.camera.PinholeCameraIntrinsic(w, h, fx, fy, cx - 0.5, cy - 0.5)
        # Open3D wants world -> camera, the pose is camera -> world, so invert
        volume.integrate(rgbd, intr, np.linalg.inv(poses[i] @ FLIP))
    return volume.extract_triangle_mesh()


def test():
    # fake flat wall 50cm in front of the camera, seen from 3 spots sliding
    # sideways. the mesh should come out flat at 50cm
    w, h = 256, 192
    K = np.array([[200.0, 0, 128], [0, 200, 96], [0, 0, 1]])
    poses = np.stack([np.eye(4)] * 3)
    poses[:, 0, 3] = [-0.05, 0, 0.05]
    depth = np.full((3, h, w), 0.5, dtype=np.float32)
    conf = np.full((3, h, w), HIGH, dtype=np.uint8)
    mesh = fuse(poses, np.stack([K] * 3), depth, conf)
    z = np.asarray(mesh.vertices)[:, 2]
    assert len(z) > 1000 and np.abs(z + 0.5).max() < 0.002, (len(z), z.min(), z.max())
    print("ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--test"]:
        test()
    elif len(sys.argv) < 3:
        print(__doc__)
    else:
        poses, K, depth, conf = load_frames(sys.argv[1])
        if "--no-icp" not in sys.argv:
            fixed, keep = line_up(poses, K, depth, conf)
            poses, K, depth, conf = fixed[keep], K[keep], depth[keep], conf[keep]
        mesh = fuse(poses, K, depth, conf)
        mesh.compute_vertex_normals()  # STL needs them
        out = sys.argv[2]
        o3d.io.write_triangle_mesh(out + ".obj", mesh)
        o3d.io.write_triangle_mesh(out + ".stl", mesh)
        save_scan(np.asarray(mesh.vertices), out + ".scan")
        print(f"{len(poses)} frames -> {len(mesh.vertices)} vertices, {len(mesh.triangles)} triangles -> {out}.obj/.stl/.scan")
