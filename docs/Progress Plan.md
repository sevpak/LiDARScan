# Progress / Plan

Last updated: 9/29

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

## 9/29

Followup to the point cloud work.

**Reading depth data**

- Started actually building the point cloud pipeline. Hooked up an `ARSessionDelegate` to the AR session so I can read raw frame data instead of just letting ARKit draw things for me
- First real bug: `frame.sceneDepth` kept coming back nil in the Xcode console even with mesh scene reconstruction turned on. Turns out enabling `sceneReconstruction` doesn't automatically give you access to depth data, it's a separate option (`frameSemantics.sceneDepth`) you have to turn on yourself. Flipped that on
- Confirmed real depth numbers by printing the center pixel's depth every 3rd frame and watching the number go up and down as I moved the phone closer and farther from things like my hand

**Filtering**

- Added confidence map reading next to depth, drops the point if confidence comes back low. Confirmed it actually catches reflective and dark surfaces like it's supposed to
- ARKit buckets every pixel into an `ARConfidenceLevel`. The exact algorithm isn't available to me, I just get a value 0 to 2: 0 = low, 1 = medium, 2 = high
- Added the distance filter, only keeping points between 0.15 and 0.8 meters, so the far background doesn't get pulled into the scan

**Pixel to 3D point**

- Started the math to turn a pixel + depth value into an actual 3D point (unprojection), using the camera's intrinsics matrix and the `simd` library for the matrix math
- Found a bug while testing this: the intrinsics matrix is calibrated to the full color camera resolution, way bigger than the 256x192 depth map, so feeding it depth map pixel coordinates directly gives wrong results. The center pixel should come out near (0, 0, depth) and instead was coming out offset way to the side
- Fixed it by scaling the focal lengths and optical center down by the ratio between the depth map size and the color image size before inverting the matrix. The center pixel now lands near (0, 0, depth) like it should
- Then moved the point from camera space into world space by multiplying it by the camera's pose (`frame.camera.transform`), so every point ends up in the same coordinate system no matter where the phone is when it sees it

**Full frame**

- Went from just the center pixel to looping over the whole depth map. Only sampling every 4th pixel in each direction for now, so about 3k pixels per frame instead of all ~49k. That's an easy knob to turn later for a denser cloud
- The intrinsics inverse and camera pose only get computed once per frame instead of once per pixel
- Kept points get stored in an array instead of printed, the console just shows how many were added each frame and the running total
- Found another bug going to the full frame: the unprojection math gives coordinates in the image convention (y pointing down, z pointing forward), but ARKit's camera space has y pointing up and z pointing back toward you. Without flipping y and z every point lands mirrored behind the camera. Never showed up with just the center pixel since its x and y are basically zero and I was only looking at depth
- Also removed the `.showFeaturePoints` debug overlay since it turned out to be the wrong tool (see 9/21)

**Voxel dedupe**

- Without any dedupe the point count just kept climbing forever, even holding the phone completely still
- Split the world into 5mm cubes using a Swift `Set` of cube coordinates. Each point gets mapped to its cube with `floor(point / voxelSize)`, and if that cube already has a point the new one gets skipped
- Tested on device: holding still, the added count drops to near zero, moving to new parts of an object it jumps back up, and the total levels off instead of growing forever

**Where it's at**

The app now builds a deduped, world space point cloud in memory while scanning. Nothing draws it yet, the points only exist as numbers in the console.

**Next**

- Metal rendering: swap `ARView` for an `MTKView` running my own `ARSession`. Split into two steps so it's easy to tell what broke if something does:
  1. Draw the camera feed as the background, so the app looks the same as now but runs on Metal
  2. Draw the points on top, positioned with the camera's current view and projection so they stay stuck to the surfaces as the phone moves
- Reset button to clear the points and the voxel grid
- Then the rest of the 9/21 plan: saving point clouds across sessions, quality and performance, and eventually meshing and export
