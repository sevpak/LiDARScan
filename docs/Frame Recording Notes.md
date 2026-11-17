# Frame Recording Notes

Walkthrough of the frame recorder (R1). Same deal as the other notes docs: anything that isn't everyday Swift gets defined where it comes up, and each piece says where it came from.

---

## Why record frames

Right now every point gets placed the moment it's scanned, using ARKit's guess of where the phone is, and then the frame gets thrown away. That guess drifts, so going back over a spot puts the new points a little off from the old ones, which is the doubled walls from the cleanup measurements. Once the frame's gone there's no way to fix it.

So now the raw data for some of the frames gets saved too. After the scan, a program on the Mac can go through them, work out where each one really belongs, and only then turn them into points. The live dots on screen don't change at all, they're just a preview now.

---

## 1. Which frames get kept (keyframes)

ARKit gives about 60 frames a second, and most of them are almost the same as the one before. Saving all of them would be ~15MB a second for nothing. So a frame only gets kept if the phone **moved more than 2cm or turned more than 3°** since the last one that got kept. Those are called **keyframes**. Holding still saves nothing, moving around saves a few a second.

```swift
let moved = simd_distance(simd_make_float3(a.columns.3), simd_make_float3(b.columns.3))
```
A pose is a 4x4 matrix, and its 4th column is where the phone is. `simd_make_float3` takes the first 3 numbers of that column (x, y, z), and `simd_distance` is the straight line distance between the two spots.

```swift
let angle = (simd_quatf(a).inverse * simd_quatf(b)).angle
let turned = min(angle, 2 * .pi - angle)
```
For the turn, the rotation part of each pose gets turned into a **quaternion** (`simd_quatf`), which is just another way of storing a rotation as 4 numbers. It's handy here because "the turn from a to b" is `a.inverse * b`, and `.angle` gives how big that turn is, no matter which axis it's around. Quaternions can describe the same turn the long way around (like turning 350° instead of 10°), so `min(angle, 2π - angle)` always takes the short way.

2cm and 3° are guesses. Smaller means more frames (bigger files, more overlap for lining up), bigger means fewer.

Frames also only get looked at when recording is on and tracking is `.normal`, since the recorder gets called after both of those checks in `session(_:didUpdate:)`.

Reference: [Apple, simd_quatf](https://developer.apple.com/documentation/simd/simd_quatf)

---

## 2. What gets saved for each keyframe

| what | size | why |
|---|---|---|
| pose | 16 floats (64 bytes) | where the phone was and which way it pointed, `frame.camera.transform` |
| intrinsics | 9 floats (36 bytes) | lens info, already scaled down to the depth map size |
| width, height | 2 x UInt32 (8 bytes) | depth map size, so the reader knows how big everything is |
| depth | 256 x 192 floats (~197KB) | the distance readings in meters |
| confidence | 256 x 192 bytes (~49KB) | how sure the sensor was about each reading, 0 low, 1 medium, 2 high |

So ~246KB per keyframe. Every keyframe is the same size, so the number of frames is just file size / chunk size, same trick as `.scan` files.

Everything gets saved, not just high confidence and not just inside the brush. Filtering happens later on the Mac, so I can try different filters on the same recording.

### Writing the matrices
```swift
for c in 0..<4 { floats += [pose[c].x, pose[c].y, pose[c].z, pose[c].w] }
for c in 0..<3 { floats += [intrinsics[c].x, intrinsics[c].y, intrinsics[c].z] }
```
These go in one number at a time instead of copying the matrix's memory straight into the file. Same padding problem as the scan library: a `simd_float3x3` is 3 columns of `simd_float3`, and each of those gets padded to 16 bytes, so the matrix is 48 bytes in memory, not 36. Writing the numbers one at a time means the file has exactly 9 floats with no padding to trip over on the Python side. The pose is a `simd_float4x4`, which doesn't have padding, but writing it the same way keeps it simple. Both go column by column, same order simd stores them.

### Copying the pixels
```swift
let rowBytes = CVPixelBufferGetWidth(buffer) * bytesPerPixel
let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
for y in 0..<CVPixelBufferGetHeight(buffer) {
    data.append(base.advanced(by: y * bytesPerRow)..., count: rowBytes)
}
```
The depth and confidence maps are **CVPixelBuffers**, Apple's type for an image in memory. Rows in one can have extra padding bytes at the end (`bytesPerRow` can be bigger than width x bytes per pixel), so it copies one row at a time and only the real pixels. The live scan code already reads rows with `bytesPerRow` for the same reason.

Reference: [Apple, CVPixelBufferGetBytesPerRow](https://developer.apple.com/documentation/corevideo/cvpixelbuffergetbytesperrow(_:)), [Apple, ARFrame.sceneDepth](https://developer.apple.com/documentation/arkit/arframe/scenedepth)

---

## 3. Writing to disk without freezing the screen

```swift
private let queue = DispatchQueue(label: "FrameRecorder")
...
queue.async {
    try self.handle?.write(contentsOf: chunk)
}
```
Everything in `session(_:didUpdate:)` runs on the **main thread**, the same one that draws the screen and handles taps. Writing to disk can take a bit, so if it happened there the screen could stutter.

A **DispatchQueue** is a line of jobs that runs on a different thread. `queue.async { ... }` drops a job in the line and moves on right away without waiting. This queue does one job at a time in order (that's the default), so chunks always land in the file in the same order they were recorded.

The copying out of ARKit's buffers still happens on the main thread, on purpose. ARKit reuses those buffers for later frames, and holding on to whole `ARFrame`s makes it stall (it prints a warning in the console about the delegate retaining ARFrames). So the main thread copies the ~246KB out right away, and the background queue only ever gets plain bytes. Copying that much a few times a second is cheap.

`FileHandle` is a file that stays open so new data can keep getting added to the end. It gets opened the first time a frame comes in.

If a write fails (like the phone runs out of space) it prints an error instead of crashing.

Reference: [Apple, DispatchQueue](https://developer.apple.com/documentation/dispatch/dispatchqueue), [Apple, FileHandle write(contentsOf:)](https://developer.apple.com/documentation/foundation/filehandle/write(contentsof:))

---

## 4. Save, reset, delete

- While scanning, frames go into `current.frames` in the app's **temporary directory**, a folder iOS gives every app for files it doesn't need to keep.
- **Save** copies it next to the `.scan` with the same name, like `2026-11-05T21-17-30Z.frames`. It's a copy and not a move so if I keep scanning and save again, the second save still has every frame, same as how the points keep piling up after a save.
- **Reset** closes the file and deletes it, and forgets the last keyframe so the next frame always gets kept.
- **Deleting a scan** in the library also deletes its `.frames`, otherwise they'd pile up invisibly since the library only lists `.scan` files.
- If the app dies mid scan, the next launch deletes the old temp file so a new scan doesn't get added onto it.

Save and reset also go through the queue, so they always happen after any writes still waiting in line.

Reference: [Apple, FileManager.temporaryDirectory](https://developer.apple.com/documentation/foundation/filemanager/temporarydirectory), [Apple, copyItem(at:to:)](https://developer.apple.com/documentation/foundation/filemanager/copyitem(at:to:))

---

## 5. `depthIntrinsics`, shared by both

The intrinsics scaling (from the bug back in September where the center pixel came out way off to the side) used to be inline in the live scan code. It's now `frame.depthIntrinsics(width:height:)` in an `extension ARFrame`, and the live scan and the recorder both call it. An **extension** adds a function to a type that already exists, so it reads like it's part of `ARFrame`.

This way the recorded frames get exactly the same intrinsics as the live points. That matters for R2, where rebuilding the points from the frames on the Mac should match the live scan.

---

## Storage

~246KB per keyframe. Moving at normal scanning speed it keeps maybe 5-10 a second, so roughly 75-150MB a minute, about the same as a minute of 4K video. Ways to shrink it later if needed: save depth as half size floats (Float16, ~40% smaller), compress it, raise the 2cm/3° thresholds, or delete the frames after the mesh is made.

First real test was two scans of a ceiling corner, 346 and 361 keyframes, 85MB and 89MB. Rebuilding the points from the frames on the Mac landed within about half a mm of the live points, so the recording and the math both check out.
