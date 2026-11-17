# Rebuild and ICP Notes

How rebuilding scans from the recorded frames (R2) and lining them up with ICP (R3) works. All of it's in `tools/rebuild_scan.py`, plus the new `--planes` thing in `tools/measure_scan.py`. Same as the other notes, anything that isn't normal Python/numpy gets explained where it shows up, with where it came from.

---

## Running it

```
python3 tools/rebuild_scan.py scans/X.frames out.scan          # ARKit's poses as is
python3 tools/rebuild_scan.py scans/X.frames out.scan --icp    # lined up with ICP first
python3 tools/rebuild_scan.py --test
python3 tools/measure_scan.py --planes 3 out.scan
```

Get the `.frames` off the phone the same way as scans (Point Cloud Cleanup Notes). Output's just a normal `.scan`, so the measure script can read it and `xcrun devicectl device copy to` puts it back on the phone to look at.

---

## 1. Reading the frames (`load_frames`)

Each keyframe is one chunk of bytes, same layout FrameRecorder.swift writes: pose (16 floats, 64 bytes), intrinsics (9 floats, 36 bytes), width and height (2 ints, 8 bytes), depth map (4 bytes a pixel), confidence map (1 byte a pixel). Every chunk's the same size so the whole file reshapes into one row per frame and each part is just a slice.

Swift stores simd matrices column by column, so after reshaping each row is actually a column. `.transpose` fixes that.

Reference: [numpy, ndarray.view](https://numpy.org/doc/stable/reference/generated/numpy.ndarray.view.html)

---

## 2. Pixels to points (`camera_points`)

Same math as the live scan in ARScanView.swift. Middle of the pixel, times inverse intrinsics, times depth, flip y and z into ARKit's camera space. Same filters too, `.high` only and 15-80cm.

Only new thing is skipping 12 pixels around the edge of the depth map (`BORDER`). Edge readings are the worst and they were making a haze leak past corners. Live scan never had it since the brush only keeps the middle of the screen. Cut the haze to about a quarter (2.14% of points more than 1cm past a surface down to 0.61%).

`to_world` moves the points with the frame's pose, same as `cameraTransform * point` in Swift.

---

## 3. Averaging into 5mm cubes (`voxel_average`)

Every point goes in a 5mm cube (`floor(point / 0.005)`) and each cube turns into the average of its points. Basically the averaging from the 11/3 plan that I skipped in the live scan.

To make it fast the 3 cube numbers get packed into one big integer (21 bits each), so `np.unique` can group everything by cube at once. `np.add.at` adds up each cube's points, then divide by the count.

Reference: [numpy, unique](https://numpy.org/doc/stable/reference/generated/numpy.unique.html), [numpy, ufunc.at](https://numpy.org/doc/stable/reference/generated/numpy.ufunc.at.html)

---

## 4. Which way the surface faces (`normals`)

A **normal** is the direction pointing straight out of a surface. ICP needs one for every model point.

Grab each point's 12 closest neighbors with a **k-d tree** (`cKDTree`, finds nearby points fast without checking every single one). Then same idea as the plane fit in measure_scan.py, the direction those 12 spread out the least in is the normal. `np.linalg.eigh` sorts them smallest first so it just takes the first one.

Reference: [scipy, cKDTree](https://docs.scipy.org/doc/scipy/reference/generated/scipy.spatial.cKDTree.html), [numpy, linalg.eigh](https://numpy.org/doc/stable/reference/generated/numpy.linalg.eigh.html)

---

## 5. ICP (`icp`)

**ICP** (iterative closest point) lines one set of points up with another. Every round, match each point to the closest model point, figure out the small turn and slide that lines the matches up best, move it, repeat. Up to 20 rounds, stops early once it's barely moving.

This is the **point to plane** version. Instead of pulling a point onto its exact match it only pulls it straight toward the surface the match is on (along the normal). On a flat wall the exact match is kind of random anyway, so this lines up way faster and doesn't care about sliding along the wall.

How the step works:
- `off` is how far each point is off its matched surface, along the normal
- a small turn `w` (around the middle of the points) and slide `t` change that by about `w·((p - center) × n) + t·n`. only works for small turns, which is fine since ARKit's guess is already close
- 6 unknowns (3 turn, 3 slide) and thousands of points, so it's least squares, same as a line of best fit
- `1e-6 * len(p)` goes on the diagonal. sliding along a flat wall doesn't change any offsets, so least squares can't decide and might pick something huge. the tiny extra makes it pick "don't move" there
- `Rotation.from_rotvec` turns the 3 turn numbers into a rotation matrix

Matches more than 3cm apart (`MATCH_DISTANCE`) get ignored, probably not the same spot.

References: Besl and McKay, "A Method for Registration of 3-D Shapes" (1992), the original ICP paper. Chen and Medioni, "Object Modeling by Registration of Multiple Range Images" (1992), point to plane. Kok-Lim Low, "Linear Least-Squares Optimization for Point-to-Plane ICP Surface Registration" (UNC tech report, 2004), the small turn trick. [scipy, Rotation.from_rotvec](https://docs.scipy.org/doc/scipy/reference/generated/scipy.spatial.transform.Rotation.from_rotvec.html)

---

## 6. Lining up the whole scan (`line_up`)

**Frame to model**, same way KinectFusion does it. Each frame gets lined up against everything lined up before it, then gets added in. Model gets rebuilt every 10 frames (`MODEL_EVERY`) since doing the tree and normals every frame is slow. ICP only uses every 4th pixel each way (`stride=4`) to keep it quick, the final rebuild uses all of them.

Two things I tried and changed:
- **every frame starts from ARKit's pose**, not the last frame's fix. starting from the last fix sounds smarter but in directions a frame can't see (sliding along a wall) the fixes wandered and added up to 8cm+ off
- **frames ICP wants to move more than 3cm get left out.** either ICP grabbed the wrong surface or ARKit was way off, can't trust either one. tried keeping ARKit's pose for those and the doubling came back

Reference: Newcombe et al., "KinectFusion: Real-Time Dense Surface Mapping and Tracking" (2011)

---

## 7. Measuring corners (`measure_scan.py --planes`)

Old measure script fits one plane, which doesn't work on a corner. `find_planes` uses **RANSAC**. Pick 3 random points, make the plane through them, count how many points are within 1cm of it. After 500 tries the plane with the most points is one of the real surfaces. Take those points out and do it again for the next one. Then each surface gets the same RMS and patch thickness as before.

Reference: Fischler and Bolles, "Random Sample Consensus" (1981)

---

## Checking it

`--test` on both scripts runs fake data with known answers:
- fake corner nudged 2° and 1.5cm off, ICP has to get it back within 1mm
- fake flat wall 1cm off, ICP has to fix the distance without sliding sideways
- fake corner with 2mm of fuzz, `--planes` has to find all 3 surfaces and get each about 2mm thick

---

## Results (11/17)

Patch thickness in mm, same two ceiling corner scans from the frame recorder notes:

| surface | scan 1 ARKit | scan 1 ICP | scan 2 ARKit | scan 2 ICP |
|---|---|---|---|---|
| wall A | 5.91 | 4.05 | 6.10 | 4.70 |
| wall B | 4.25 | 2.22 | 7.77 | 4.01 |
| ceiling | 5.20 | 2.81 | 6.36 | 2.26 |
| frames left out | | 4 of 346 | | 49 of 361 |

Still a thin haze leaking past the corners, ~0.6% of points more than 1cm past a surface, almost nothing past 2cm. Tried dropping pixels that see the wall at a steep angle (60-80° cutoffs), didn't change anything. Probably the LiDAR light bouncing off one wall onto the other before coming back, so it reads too far. Leaving it for now, TSDF averages every spot over all the frames so it should get outvoted.
