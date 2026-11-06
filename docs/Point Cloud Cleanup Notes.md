# Point Cloud Cleanup Notes

Walkthrough of the point cloud cleanup work, one step at a time. Same deal as the scan library notes: anything that isn't everyday Swift or Python gets defined where it comes up, and each piece says where it came from.

---

## 0. Measuring scans (`tools/measure_scan.py`)

### Why measure first
Every cleanup step is supposed to make the cloud less noisy or more accurate. Without numbers I'd just be eyeballing dots on a phone screen, so this script reads a saved scan and prints a few numbers I can compare before and after each change.

### Getting scans off the phone
```
mkdir -p ~/Desktop/scans/baseline
xcrun devicectl device copy from --device 0925F1DF-67DB-5040-AE9A-635E49277AE3 --domain-type appDataContainer --domain-identifier sevpak.Lidar-Scan --source Documents/scans --destination ~/Desktop/scans/baseline
```
`devicectl` is Apple's command line tool for talking to a plugged in device, it comes with Xcode. `appDataContainer` plus the bundle id means "this app's own folder on the phone", and `Documents/scans` is the folder `ScanStore` saves into. The destination folder has to already exist or it errors out, that's what the `mkdir -p` is for.

Reference: `xcrun devicectl device copy from --help` lists every flag.

### Reading the file
```python
np.fromfile(path, dtype="<f4").reshape(-1, 4)[:, :3]
```
**numpy** is the standard Python library for math on big arrays of numbers. `fromfile` reads the whole file as one long list of 32-bit floats (`<f4` means little endian float32, which is what the iPhone uses). Every point is 16 bytes, which is 4 floats: x, y, z, and the padding from `simd_float3` (Scan Library Notes, section 1). So `reshape(-1, 4)` groups them 4 at a time and `[:, :3]` drops the padding.

Reference: [numpy.fromfile](https://numpy.org/doc/stable/reference/generated/numpy.fromfile.html)

### Noise: fitting a plane
On a flat wall every point should sit on one flat surface. How far the points are off that surface is the noise.

```python
center = points.mean(axis=0)
normal = np.linalg.svd(points - center, full_matrices=False)[2][-1]
```
A **plane** is a flat surface. It's described by one point on it (`center`) and its **normal**, the direction sticking straight out of it.
- the best fit plane always goes through the average of all the points, so that's the center
- **SVD** (singular value decomposition) is a standard linear algebra tool. Here it finds the directions the points are spread out along, from most spread to least. A wall is spread out a lot left/right and up/down but barely at all front to back, so the least spread direction (the last one) is the normal. This is the textbook way to fit a plane to a bunch of points (total least squares)

Then each point's distance to the plane is `(point - center) · normal` (dot product), and **RMS** (root mean square: square every distance, average them, square root) turns all of them into one number in mm.

Reference: [numpy.linalg.svd](https://numpy.org/doc/stable/reference/generated/numpy.linalg.svd.html)

### Floaters vs fuzz
Two kinds of noise, and they come from different things:
- **fuzz**: the surface is thick instead of thin, points scattered a few mm in front of and behind it
- **floaters**: random dots way off the surface, mostly at object edges

A few floaters 10cm off make the RMS huge and also drag the plane, so one number mixes both together. The script fits twice: once with everything, then again with only the points within 2cm of the first plane. It prints:
- `plane RMS, all points`: everything, floaters included
- `plane RMS, within 2cm`: just the fuzz
- `floaters (over 2cm off)`: what percent of points got thrown out

2cm (`FLOATER_CUTOFF` at the top) is a guess, anything that far off a wall obviously isn't the wall.

### Patch thickness
RMS over the whole wall mixes two different things: a wall that's a little bent overall, and a wall that's thick in one spot because two passes didn't line up. The first one doesn't really matter, the second one is the misalignment problem.

So the script also chops the plane into 30cm squares (`PATCH_SIZE`), measures how spread out the points are inside each square on its own (standard deviation of their distance to the plane), and prints the median across all the squares. A gentle bend barely changes anything inside one 30cm square, but two layers 12mm apart make that square way thicker.
- squares with fewer than 200 points get skipped so a few stray dots don't count as a patch
- it only uses points within 2cm, same as the "within 2cm" RMS. Layers further off than that already show up in the floaters percent
- median instead of average so a couple of weird squares (a light switch, a door frame) don't swing it

The test makes the same fake wall but shifts half the points 12mm, and checks patch thickness comes out over 5mm.

### Size: bounding box
For the box scan I want W x D x H to check against a ruler. The **bounding box** is the smallest box that holds every point (same idea as `OrbitCamera.frame`).

The app leaves ARKit on `.gravity` world alignment, where world y is parallel to gravity, so height is just highest y minus lowest y. But the real box can sit at any angle on the table, and measuring a turned box along x and z comes out too big. So the script spins the points around y one degree at a time from 0 to 89, measures width and depth each time, and keeps the angle with the smallest footprint (width × depth). That's the angle where the measuring box lines up with the real box's sides. Only 90 tries needed since turning a box 90 degrees just swaps width and depth.

Two versions get printed:
- `all points`: true min to max. One floater makes this way too big
- `middle 98%`: cuts off the lowest 1% and highest 1% in each direction first (`np.percentile`), so a few floaters don't count. Comes out a little smaller than the real box since it trims some real edge points too

If any of the table got brushed in it counts toward the height, so brush just the box.

Reference: [Apple, ARConfiguration.WorldAlignment.gravity](https://developer.apple.com/documentation/arkit/arconfiguration/worldalignment-swift.enum/gravity), [numpy.percentile](https://numpy.org/doc/stable/reference/generated/numpy.percentile.html)

### Checking the script
`python3 tools/measure_scan.py --test` makes two fake scans where I already know the answer, saves them in the same 16 byte layout, and runs the script on them:
- a tilted 1m wall with 2mm of fuzz and 5% floaters 5-20cm off it: has to come back about 2mm RMS within 2cm and about 5% floaters
- a 300 x 200 x 100mm box turned 30 degrees: has to come back 300 x 200 x 100 within 3mm

It also checks the points read back exactly the same as what was written, so the 16 byte layout is covered too. Prints `ok` if everything passes.

---

## 1. Quick capture fixes

Four small changes in `ARScanView.swift` plus a hint in `ContentView.swift`. None of them add much code, they mostly stop bad data from getting in.

### Only scanning when tracking is good
```swift
guard case .normal = frame.camera.trackingState else { return }
```
Every frame ARKit reports a **tracking state**, how sure it is about where the phone is right now. `.normal` means it's confident. `.limited` means it's guessing, and comes with a reason: moving too fast (`.excessiveMotion`), not enough detail in view to track (`.insufficientFeatures`), still starting up (`.initializing`), or trying to find its spot again (`.relocalizing`).

Before, the code never checked this. Every point gets placed using where ARKit thinks the phone is, so if that guess is off, every point from that frame lands in the wrong spot, and they stay there forever since saved points never move. Now the whole frame gets skipped unless tracking is `.normal`.

`guard case .normal = ...` is Swift's way of checking which case an enum is when the enum carries extra info (like the reason inside `.limited`). A plain `==` doesn't work there.

Reference: [Apple, ARCamera.TrackingState](https://developer.apple.com/documentation/arkit/arcamera/trackingstate-swift.enum)

### The hint on screen
```swift
func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
    switch camera.trackingState {
    case .normal:
        onTrackingHint?(nil)
    case .limited(.excessiveMotion):
        onTrackingHint?("Slow down")
    default:
        onTrackingHint?("Tracking lost, not scanning")
    }
}
```
ARKit calls this only when the tracking state changes, not every frame, so it's a cheap spot to update the hint.

`onTrackingHint` is a **closure**, a function stored in a variable. ContentView fills it in when the screen shows up:
```swift
coordinator.onTrackingHint = { trackingHint = $0 }
```
So whenever the coordinator calls it, ContentView's `trackingHint` gets set to the message (or nil). It's the same problem as the record button and brush slider: SwiftUI can't see changes inside the Coordinator, so the change has to get handed over to something SwiftUI does watch. The button and slider push from ContentView into the coordinator, this goes the other way.

The hint only shows while recording, since that's the only time frames get skipped. It's a `Text` with `.glassEffect()` at the top center so it matches the other buttons.

Reference: [Apple, session(_:cameraDidChangeTrackingState:)](https://developer.apple.com/documentation/arkit/arsessionobserver/session(_:cameradidchangetrackingstate:))

### Only keeping high confidence
```swift
guard confidence == .high else { continue }
```
Used to be `!= .low`, which kept medium too. Medium shows up mostly at the edges of objects, where one depth pixel covers some of the object and some of whatever's behind it. The sensor ends up somewhere in between, which puts a dot floating in the air between the two. Expect fewer points and the edges to get trimmed a little.

Reference: [Apple, ARConfidenceLevel](https://developer.apple.com/documentation/arkit/arconfidencelevel)

### Turning off the mesh
Deleted `config.sceneReconstruction = .mesh`. That made ARKit build its own 3D mesh of the room the whole time, but nothing has read it since the switch to my own point cloud, so it was extra work for the phone for nothing. Depth still needs `frameSemantics.sceneDepth`, which stays on.

If I do the ARKit mesh export skeleton later, it's one line to turn back on.

Reference: [Apple, sceneReconstruction](https://developer.apple.com/documentation/arkit/arworldtrackingconfiguration/scenereconstruction)

### Half pixel fix
```swift
let pixel = simd_float3(Float(x) + 0.5, Float(y) + 0.5, 1)
```
The brush check already used `x + 0.5`, the middle of the pixel, but the unprojection used plain `x`, the top left corner. So the point being kept and the spot being checked against the circle were half a pixel apart. A depth pixel covers about 2mm at 40cm away, so it was about a 1mm shift. Too small to really show up in the numbers, but now both use the middle.

The middle makes more sense anyway, since the depth reading is for the whole pixel, not its corner. It also matches how the intrinsics get scaled down, which treats pixel `x` as covering `x` to `x + 1`.

Reference: [Apple, ARCamera.intrinsics](https://developer.apple.com/documentation/arkit/arcamera/intrinsics)
