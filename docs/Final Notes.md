# Final Notes

Last updated: 12/15

Where the project actually ended up. Everything else in `docs/` got written as I went, so it's basically scratchwork. Each one's right for the day it was written, but a lot got changed after.

How I used AI on this project is in [AI Disclosure](AI%20Disclosure.md).

---

## Where it's at

Everything below is what's on `main`.

**Scanning**
- Opens straight to the camera. Hit record and it builds a point cloud live from the LiDAR depth map, drawn over the camera feed with Metal
- Every 3rd frame, `.high` confidence only, 15-80cm away, inside the brush circle, deduped on a 5mm grid. Skips frames when ARKit isn't sure where the phone is
- Also records keyframes (raw depth, confidence, pose, intrinsics) every time the phone moves 2cm or turns 3°, that's what the mesh gets built from
- Info panel at the top (points, time, frames, tracking, distance), brush slider on the right, dock at the bottom (Library, Clear, record, Save). Save asks for a name

**Library and viewer**
- List of saved scans with a thumbnail, name, date, point count and mesh / uploaded tags. Swipe to delete
- Viewer shows the scan in a grey void with an orbit camera, drag to spin, two fingers to move, pinch to zoom, tap the name to rename

**Meshing and export**
- Make mesh in the viewer does TSDF (3mm voxels) + marching cubes right on the phone, then drops loose pieces under 5% of the biggest one. ~10s on the fan scan
- Saves an .obj and .stl next to the scan, in meters. Export shares both
- ICP is a switch on the Account & Settings page, off by default. Helps on room corners, makes single objects worse
- Run builds Release on purpose (shared scheme), meshing is really slow in Debug

**Server**
- Flask + SQLite on a free GCP e2-micro, HTTPS on the bare IP with a Let's Encrypt cert that renews itself
- App signs in and uploads, the site at https://34.169.108.230 shows your scans in 3D with downloads, Download from account pulls them onto another phone. None of it's needed to scan or mesh

**Mac side**
- `tools/measure_scan.py`, `rebuild_scan.py`, `make_mesh.py` for checking scans, `mesh_check.sh` and `app_check.sh` build the app's Swift on the Mac and test it, `server/test_app.py` for the server. How to run them is in the README

**Files each scan saves** (`Documents/scans/` on the phone)

| file | what |
|---|---|
| `X.scan` | the points, raw `simd_float3` bytes (16 each) |
| `X.frames` | the keyframes, for meshing |
| `X.obj` / `X.stl` | the mesh, once it's made |
| `X.json` | the name |
| `X.png` | the library thumbnail |

### MVP

The MVP from the 9/8 plan was scanning an object and exporting an OBJ/STL at real world scale for Blender and SolidWorks. That's done, the export's in meters straight from ARKit. The 9/8 plan also had measuring it against the real object for an accuracy number, that ended up as a next step instead.

### Next steps

Same as the poster. These are for after the capstone if I keep going with it on my own, not part of the project:
- Sharpen depth and add color using the camera (the bilateral upsampling from the proposal)
- Clean up meshes for 3D printing (fill holes so the STL is watertight, cut the floor off, decimate)
- Measure real objects for an accuracy number (`measure_scan.py` can already measure walls and boxes)
- Show CAD models in the real world with AR (the stretch goal from the proposal)

---

## How it changed from the plan

The big picture stayed the same as the proposal: scan with LiDAR, keep a library, export OBJ/STL for CAD. How it gets there changed a lot as I went:
- Planned to lean on ARKit's built in mesh and Model I/O. Ended up building my own point cloud, TSDF and marching cubes, and writing the OBJ/STL by hand. ARKit's just tracking and depth now
- Wasn't sure if meshing could run on the phone or would need a computer. It ended up on the phone in ~10s, the Python on the Mac is just for checking it
- The library got cut from the MVP on 9/8 but got built anyway since it was quick. The server wasn't planned at all
- ICP helped on room corners but made single objects worse, so it's a switch that's off by default

---

## Timeline

| when | what | where |
|---|---|---|
| late Aug | proposal, written version and slides | [Sean Evpak Capstone Proposal.pdf](Sean%20Evpak%20Capstone%20Proposal.pdf), [Capstone Project Proposal.pdf](Capstone%20Project%20Proposal.pdf) |
| 9/8 | Xcode project, ARKit session with the LiDAR mesh drawn over the camera, running on my phone. Plan updated | PR #1-5, [Progress Plan](Progress%20Plan.md) 9/8 |
| 9/21 | mesh overlay swapped for ARKit's feature points, didn't work, decided to build my own point cloud | PR #6-7, Progress Plan 9/21 |
| 9/29 | reading depth, the intrinsics scaling bug, flipping y and z, whole frame every 4th pixel, 5mm voxel dedupe | PR #8-10 (notes were in PR #11, never merged) |
| 10/6 | drawing the camera and points with Metal, reset and record/stop buttons, README | PR #12-17 |
| 10/13 | only scan inside the circle, slider for its size | PR #18 |
| 11/3 | scan library, viewer with the orbit camera, depth buffer | PR #19, [Scan Library Notes](Scan%20Library%20Notes.md), Progress Plan 11/3 |
| 11/5 | `measure_scan.py`, capture fixes (tracking check, high confidence only, ARKit mesh off, half pixel) | PR #20, [Point Cloud Cleanup Notes](Point%20Cloud%20Cleanup%20Notes.md), Progress Plan 11/5 |
| 11/17 | frame recorder, rebuilding on the Mac, ICP | PR #21, [Frame Recording Notes](Frame%20Recording%20Notes.md), [Rebuild and ICP Notes](Rebuild%20and%20ICP%20Notes.md), Progress Plan 11/17 |
| 12/1 | TSDF + marching cubes on the phone, OBJ/STL export, ICP off by default | PR #22-23, [Meshing Notes](Meshing%20Notes.md), Progress Plan 12/1 |
| 12/1 | scan server and site | PR #24, [Scan Server Plan](Scan%20Server%20Plan.md), [Scan Server Notes](Scan%20Server%20Notes.md), `server/README.md` |
| 12/1 | app UI update, scan names, thumbnails, upload status, settings page | PR #25-26, [App UI Notes](App%20UI%20Notes.md) |
| 12/15 | cleanup for turning in, Release scheme, these notes | PR #27 |

---

## On a branch, not in main

`scan-quality` has stuff I was trying near the end that didn't make it into the project. It's not tested enough to merge, so it stays on its own branch:
- hides dots on the far side of things while scanning, shades them by which way the surface faces
- saves a color image with each keyframe
- meshes with medium confidence too so thin parts like chair spokes show up
- fps and temperature in the info panel, version in settings
- reads frames one at a time and writes meshes in pieces so big scans don't run out of memory
- ICP only turns around up and picks points from every direction the surfaces face
