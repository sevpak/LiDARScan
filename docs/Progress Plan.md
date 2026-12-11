# Progress / Plan

Last updated: 12/1

## 9/8

**Where I'm at**

Got the app running on my phone today. It opens straight to the camera and runs an ARKit session with the LiDAR mesh drawing over everything in view. Signing works, it installs on device, and the camera permission is set up. So the basic phase 0 setup is done.

**What changed**

After getting this working I realized ARKit already handles a lot of what I was planning to build myself (world tracking, a live mesh, exporting to OBJ). The part that is actually mine to build is getting real resolution out of the scan, since the LiDAR sensor is only 256x192. Most of the work should go there.

Two changes to the plan:

1. Move export into the MVP. The whole point of the app is getting a model into SolidWorks or Blender, so a scan I can only rotate around inside the app does not really prove the idea works. Export is also pretty easy with Model I/O.

2. Move the scan library out of the MVP. It is mostly UI work and it does not need to happen until the scanning pipeline is solid.

**Plan**

1. (done) ARKit session running on device
2. Skeleton: pull ARKit's built in mesh, export it to OBJ and STL, confirm it opens in Blender and SolidWorks at the right real world scale
3. Frame recorder: during a scan, save depth, confidence map, color image, and camera pose for each kept frame to disk
4. TSDF fusion and marching cubes, run against the recorded scans instead of live. This is the core of the project. Benchmark performance early so I know whether it can run on the phone or needs to run on a computer.
5. Bilateral upsampling to sharpen the depth against the camera image, plus baking color onto the mesh
6. Cleanup: outlier removal, hole filling, and decimation so the STL comes out watertight
7. Validation: scan a few different real objects, measure them by hand, and compare against the exported model to get an actual error number

**MVP**

Scan an object and export an OBJ/STL that opens at the right scale in both Blender and SolidWorks, and that I have actually measured against the real object.

**Not in the MVP**

- Scan library and viewing old scans in the app
- High fidelity models or perfect color
- The AR projection stretch goal. That is a separate track, only if there is time.

## 9/21

After playing around with the demo, I realized the mesh just isn't great visual feedback while scanning. It covers basically everything in view, so it's hard to tell what's actually been captured well versus what's just background.

Tried swapping the mesh wireframe (`.showSceneUnderstanding`) for ARKit's built in `.showFeaturePoints` option instead, hoping a scatter of dots would look better and give clearer feedback on coverage. Didn't really work out.

Turns out `.showFeaturePoints` is the wrong tool for this. Digging into it more:
- It's deprecated
- Those points aren't actual scan data anyway, they're just points ARKit triangulates internally to figure out where the camera is (tracking), not a representation of the surface
- They're transient, ARKit re-detects them every frame instead of remembering anything, so they never build up into a denser cloud like I want
- Can't control how they look (size, shape) since it's just a debug flag on `ARView`, not a real API you can configure

So I'm going to have to build my own point cloud instead. Honestly needed to do this anyway since I need access to the raw point data eventually, not just a debug visual.

**The plan for the point cloud:**

- Only process every 3rd frame, for performance and because we don't need that many dots anyway: `ARSessionDelegate`'s `session(_:didUpdate:)` callback from `ARKit`
- Grab depth + confidence each frame so we can filter out noise and only keep a specific distance range: `ARFrame.sceneDepth`, an `ARDepthData` object from `ARKit`, holding `.depthMap` and `.confidenceMap`
- Use the confidence value to throw out noisy points, ARKit gives a confidence rating per point: `ARConfidenceLevel` enum from `ARKit`
- Need camera pose and lens math because the depth value is only measured relative to where the camera currently is in 3D space: `ARFrame.camera.transform` and `ARFrame.camera.intrinsics`, both `ARKit`
- All this 3D data (points, camera position, lens info) is represented with matrices up to 4x4, so `simd` gives us the variable types and matrix/vector math to actually work with it: low level math library, not ARKit specific
- Distance filter: plain Swift, no library needed, if a point falls outside the decided distance range just drop it
- Voxel dedupe: basically a Swift set or dictionary representing a 3D grid over the scan area at some chosen granularity, skips adding a new point if that grid cell is already filled. Stops the cloud from exploding with duplicate points when the camera sits still or re-scans the same spot
- Rendering, the part I know least about: swap `RealityKit`'s `ARView` for `MTKView` and the `Metal` framework directly. `ARView` is too limited for customizing how points look. `Metal` is the low level graphics API that basically everything on iOS runs on, RealityKit itself is built on top of it. Going one level lower gets us direct access to a "draw as points" mode, `MTLRenderCommandEncoder.drawPrimitives` with the point primitive type, which should let us draw a ton of dots in 3D space efficiently
- Reset button: just a normal SwiftUI `Button` on screen that clears the accumulated points array so I can start a fresh scan without restarting the app

Also confirmed the current mesh overlay was never actually being saved anywhere, it's just a live in memory visualization that disappears the moment the app closes.

**Plan going forward:**

- Save point clouds across sessions so they can be stored and viewed later, kind of like a scan library
- Improve point cloud quality and keep an eye on performance
- Eventually turn the point clouds into actual 3D meshes so they're cohesive exportable objects, this sets up the actual export step
- Want to nail down point cloud quality before meshing, since better point clouds should mean better meshes
- Everything else from the original plan still applies after that

## 11/3

Got the scan library working. Did it before meshing since it was way less work. There's a save button next to reset now that shows up when you're not recording, and a library button in the top left that lists every saved scan with the date and how many points it has. Swipe to delete.

Opening a saved scan shows it in a grey void instead of over the camera, since if you're looking at it later you're probably not standing in the same spot to line it back up anyway. No ARKit running means no camera position though, so made an orbit camera, basically a fake camera that always points at the middle of the scan and moves around it. One finger spins, two fingers move it, pinch zooms, and there's a reset view button if you lose it.

Scans just get saved as the raw bytes of the points array, no JSON or anything. Point count is just the file size / size of one point.

Viewer looked really weird at first when rotating, kind of inside out, like the far points were getting bigger. The math was fine, the problem was nothing was telling your eyes what's in front:
- No depth buffer, so dots on the back could draw over the front
- Every dot was 5px no matter how far away

Added a depth buffer and made the dots shrink with distance (faster than real perspective in the viewer so it's easier to tell). Helped but still got confusing after looking underneath and spinning it around. Turns out the controls were backwards from Blender, dragging moved the camera with your finger so the scan turned the opposite way. Flipped it and it's way better.

**Plan going forward:**

Point cloud still has a lot of noise and stuff doesn't always line up with where it was scanned, want to fix that before meshing. Went through the capture code, main things:
- Only add points when `frame.camera.trackingState` is `.normal`, right now it keeps adding them even when ARKit isn't sure where the phone is
- Only keep `.high` confidence, medium is mostly edges where it mixes up the object and the background and makes floating dots
- Average all the readings in each 5mm cube instead of keeping whichever point got there first, and drop cubes that only got seen once or twice
- Try `smoothedSceneDepth` instead of `sceneDepth`
- Skip frames when the phone's moving fast
- Clean up isolated points on save
- Turn off `sceneReconstruction = .mesh`, nothing uses it anymore

Want to actually measure it instead of eyeballing. Scan a flat wall and check how thick the points are for noise, scan a box I measured with a ruler for accuracy. Covers the validation step from the original plan too.

Real fix for stuff not lining up is probably recording frames during the scan and combining them after (step 3 from the original plan), leads into meshing anyway.

## 11/5

Did the small fixes from last time. Only adds points when `trackingState` is `.normal` now and shows a hint at the top if it's not, only keeps `.high` confidence, turned off the mesh, and fixed a half pixel offset between the brush check and the unprojection.

Also wrote a Python script (`tools/measure_scan.py`) to actually measure scans. Fits a flat surface to a wall and checks how thick it is in 30cm patches. Baseline floor was 1.8mm, walls were 5.6-5.8mm because they're doubled up. Going back over a spot puts the new points a little off from the old ones since ARKit's guess of where the phone is drifts.

Rescanned after the fixes and it came out about the same (walls 6.7mm, floor 2.7mm). Going back over spots doubles things way more than the fixes change anything, and every scan comes out different depending on how I move, so comparing scans can't really tell if the code helped. The tracking hint works when I swipe out of the app but ARKit never says tracking is bad while it's drifting, so it doesn't catch it.

**Plan going forward:**

Skipping the rest of the cleanup (smoothed depth, averaging) since that mostly helps fuzz and the floor shows fuzz is already about as low as the sensor gets. Drift is the real problem.
- Record frames during the scan (depth, confidence, pose, intrinsics), only when the phone moved ~2cm or turned ~3°
- Rebuild the cloud on the Mac from the frames as a sanity check
- Line up the frames with ICP, can run the same recording with it on and off so it's a fair test
- TSDF + marching cubes for the mesh, then export

Prototyping on the Mac in Python first, then deciding if it goes on the phone.

## 11/17

Frame recorder works. Saves a `.frames` file next to each scan with depth, confidence, pose and intrinsics, only when the phone moved ~2cm or turned ~3°. About 85MB for a ceiling corner. Rebuilt the points from the frames on the Mac and they landed within like half a mm of the live points, so the recording's good.

Got ICP working too (`tools/rebuild_scan.py`). Lines up each frame against everything before it, starting from ARKit's pose every time, and leaves out frames it wants to move more than 3cm. Also added `--planes` to the measure script so it can measure each surface of a corner separately.

Ran the same two recordings with and without ICP. Walls went from 4.3-7.8mm down to 2.2-4.7mm, ceiling's down to 2.3-2.8mm which is about the floor fuzz from 11/5, so most of the doubling there is gone. Second scan dropped 49 of 361 frames though, gotta watch that.

There's still some haze leaking past the corners, kinda like paint getting under tape. Skipping 12 pixels around the edge of the depth map cut it to about a quarter, ~0.6% of points now. Tried throwing out pixels that see the wall at a steep angle, didn't do anything. Moving on for now, TSDF should mostly average it out.

**Plan going forward:**

- TSDF + marching cubes on the Mac, then export OBJ/STL
- Come back to the corner haze if it shows up in the mesh. Could only use the middle of each frame like the brush, or filter where the depth bends sharp
- Tune `MATCH_DISTANCE` if scans keep dropping a bunch of frames

## 12/1

Meshing works on the phone now. Open a saved scan, tap Make mesh, and it does TSDF + marching cubes right there, no Mac. Saves an .obj and .stl next to the scan and there's a share button to export them. Wrote `tools/make_mesh.py` with Open3D first as the answer key, the Swift version matches it within 1mm on ~99% of vertices with ICP off.

First try on the phone took 10-20 min. Turns out Xcode builds Debug by default which turns off the optimizer, and that stays on the phone even opening the app from the home screen. Switched the scheme to Release and it's ~10s.

Mesh first showed up as a giant fan of spikes. `SIMD3<UInt32>` gets padded to 4 numbers but the GPU reads 3 at a time, so it read the padding as corner 0. Same padding thing as the points from 11/3.

Scanned a tower fan and it had a flap hanging off the side and some floating blobs. Flap was ICP's fault, without it the fan came out clean. A corner has 3 walls to line up against, the fan's mostly floor and one skinny post so ICP can slide frames the wrong way and still fit. Made ICP a switch, off by default. Blobs were small loose pieces, so anything under 5% of the biggest piece gets dropped after meshing now. 662 pieces down to 6.

Some holes left in the fan but that's mostly me missing spots while scanning.

Got a scan server up so I can get scans off the phone without AirDrop. Flask on a free e2-micro on GCP, no domain, HTTPS straight on the IP with a Let's Encrypt IP cert. Those only last 6 days so there's a timer that renews it.

App can sign up / sign in and upload a scan with its mesh, the site shows your scans with a 3D viewer (points or mesh) and download buttons. Uploading the same scan again just replaces it. Added Remove from site so I can show uploading again without deleting it off the phone. Also a Download from account button so a second phone can pull everything down. Everything else still works without signing in.

Cleaned up the app UI too, it felt plain and didn't tell you much. Scanning screen has an info panel now (points, time, frames, tracking, distance) and a labeled bar at the bottom. Save asks for a name so the date isn't the title, skip and it's Untitled scan. Library has little thumbnails and mesh / uploaded tags, and the upload button says if it's on the site already or needs the new mesh. Added an Account & Settings page with who you're signed in as, the ICP switch and storage.

**Plan going forward:**

- Export the fan, open it in Blender and SolidWorks, check it comes in at the right size. Measure the real fan with a tape measure and compare, that's the last part of the MVP
- Scan a box too since flat sides and sharp edges are easier to measure
- Show what's been covered while scanning so I stop missing spots
- Cut the floor off so the export is just the object
- Fill holes so the STL is watertight
- Come back to ICP if a scan needs it, maybe only match surfaces facing the same way
- Color last
