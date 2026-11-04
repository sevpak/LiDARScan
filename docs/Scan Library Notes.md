# Scan Library Notes

Walkthrough of everything the scan library adds. The order follows what happens when you tap the Library button, all the way to a dot showing up in the grey void.

Whenever a word comes up that isn't everyday Swift, I define it right there. Almost all of this is Apple docs, standard Swift/SwiftUI patterns, or textbook graphics math. I call out the reference for each piece.

---

## Big picture

Four new files and four changed ones.

**New**
- `ScanStore.swift`: reading and writing scans on disk.
- `OrbitCamera.swift`: a math object that remembers where a pretend camera is and which way it's pointing while viewing a saved scan.
- `ScanViewerView.swift`: the screen that shows one saved scan.
- `ScanLibraryView.swift`: the list of saved scans.

**Changed**
- `ARScanView.swift`: one small change so the save button can read the points.
- `Renderer.swift`: now has two modes. `.ar` is the old live scanning behavior. `.viewer` skips the camera feed and uses the OrbitCamera instead. Also got a depth buffer (section 4).
- `Shaders.metal`: dots now shrink with distance instead of always being 5 pixels (section 4).
- `ContentView.swift`: wrapped in a `NavigationStack` so it can open the library screen, plus a new Library button and Save button.

Why it's split up like this: saving and viewing each get their own file, and the live scanning code barely changes. The one shared piece is the Renderer, since both screens need to draw dots. Giving it a mode switch was simpler than making two copies of it.

---

## 1. `ScanStore.swift`

### What it does
Saves point clouds to disk and reads them back. One file per scan.

### Where scans live
`FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]` is Apple's standard way to get the app's **Documents directory**, which is a folder iOS gives every app for files it wants to keep. I make a `scans/` folder inside it so scans don't get mixed in with anything else later.

Reference: [Apple, File System Basics](https://developer.apple.com/library/archive/documentation/FileManagement/Conceptual/FileSystemProgrammingGuide/FileSystemOverview/FileSystemOverview.html). Pretty much every "save a file on iOS" tutorial uses this same line.

### The file format
A scan file is just the raw bytes of the `[simd_float3]` array written straight to disk. No JSON, no header, nothing else.

A **`simd_float3`** is Apple's type for three floats together (x, y, z), from the `simd` math library. It's what the point cloud already uses for every point.

Why raw bytes: saving 100k points as JSON text would take a few MB and need parsing code. Raw bytes are 1.6 MB and loading is a single copy. The point count doesn't need to be stored either, since it's just the file size divided by the size of one point.

The catch: `MemoryLayout<simd_float3>.stride` is **16 bytes, not 12**. Three floats are 12 bytes, but Swift pads `simd_float3` out to 16 so the CPU and GPU agree on how it's laid out in memory. Save and load both use `.stride`, so they always agree. If one used 12 and the other used 16, every point after the first would come back scrambled.

Reference: [Apple, SIMD3](https://developer.apple.com/documentation/swift/simd3). The same padding is why `Renderer.swift` already used `.stride` when sending points to the GPU.

### `save(_ points:)`
```swift
let data = points.withUnsafeBufferPointer { Data(buffer: $0) }
try data.write(to: url, options: .atomic)
```
`withUnsafeBufferPointer` sounds scary but it just means "let me look at the array's raw memory for a second." `Data(buffer:)` copies those bytes into a `Data`, which is Swift's plain bag-of-bytes type. Then `.write(to:options: .atomic)` saves it. `.atomic` means it writes to a temp file first and then swaps it in, so if the app dies halfway through you don't end up with half a scan.

The filename is the date in ISO-8601 format (like `2026-10-28T22:30:00Z`) with the colons changed to dashes, because colons in filenames are annoying.

### `load(_:)`
```swift
let data = try Data(contentsOf: url)
let count = data.count / MemoryLayout<simd_float3>.stride
var out = [simd_float3](repeating: .zero, count: count)
_ = out.withUnsafeMutableBytes { data.copyBytes(to: $0) }
```
Read the file, work out how many points fit in it, make an array that size, and copy the bytes into it. It's `save` run backwards.

### `list()`, `delete(_:)`, `pointCount(of:)`, `displayDate(for:)`
- `list()` gets everything in `scans/`, keeps the `.scan` files, and sorts by modified date, newest first.
- `delete` is one call to `FileManager.default.removeItem(at:)`.
- `pointCount` reads the file size without opening the file and divides by 16. That's how the list shows "12,340 points" without loading every scan.
- `displayDate` gets the file's modified date and turns it into something like "Oct 28, 2026 at 10:30 PM" using `DateFormatter`. Simpler than parsing the filename back into a date.

### Where it came from
All standard library stuff: `FileManager`, `Data`, `MemoryLayout`, `DateFormatter`, `URL`. The only part that isn't beginner Swift is using `withUnsafeBufferPointer` to turn an array into bytes, and that's from Apple's `UnsafeBufferPointer` docs. It shows up a lot in Metal and audio code.

---

## 2. `OrbitCamera.swift`

### What it does
When viewing a saved scan, ARKit isn't running, so there's no real camera position anymore. I need a **pretend camera** that remembers "I'm standing here, looking this way," so the code can work out where each dot lands on screen.

An **orbit camera** is a pretend camera that always points at one target spot and moves around it on an invisible ball. It can go up and down, spin around, or move closer and farther, but it's always looking at the target. Blender's viewport and most 3D model viewers work this way.

### The four values it stores
- `target`: the spot it orbits around (a `simd_float3`).
- `distance`: metres from the target to the camera.
- `yaw`: how far it has spun left or right around the vertical axis, in radians.
- `pitch`: how far it has tilted up or down. This is capped just short of straight up and straight down. Right at vertical, "which way is right" stops making sense and the camera would suddenly flip.

### `eye` (where the camera actually is)
```swift
let x = distance * cos(pitch) * sin(yaw)
let y = distance * sin(pitch)
let z = distance * cos(pitch) * cos(yaw)
return target + simd_float3(x, y, z)
```
These are **spherical coordinates**, which describe a position as a distance plus two angles instead of x/y/z. With yaw 0 and pitch 0, the camera sits straight out along +Z from the target. Changing yaw swings it around the side, and raising pitch lifts it up. It's the standard trig formula, nothing custom.

### `orbit`, `zoom`, `pan`
These change the stored values when a gesture happens.
- `orbit` adds to yaw and pitch.
- `zoom` divides distance by the pinch scale, so pinching out makes the distance smaller.
- `pan` slides the target sideways or up and down, so a two-finger drag moves the whole scene with your fingers.

To pan, the code needs to know which way is "right" and "up" for the camera right now. It gets that with a **cross product**, which takes two directions and gives back a third that's at a right angle to both. Forward crossed with world-up gives the camera's right, and right crossed with forward gives the camera's up.

### `frame(points:)`
When a scan opens, the code has no idea where in the room it was scanned. So it goes through every point to find the smallest and largest x, y, and z (the **bounding box**, the smallest box that holds every point). It aims at the middle of that box and backs up far enough to fit the whole thing. Without this the viewer would usually open to an empty grey screen.

It also puts yaw back to 0 and pitch back to `startPitch` (0.3 radians, a little above the scan looking down). A brand new camera already starts there, so this doesn't change how a scan opens, but it means calling `frame` again on a camera you've been dragging around puts it back exactly where it started. That's all the reset view button does (section 5).

### `view()`: the view matrix
A **matrix** here is a 4x4 grid of 16 numbers. Multiplying a point by it moves, rotates, or squishes the point all at once.

The **view matrix** moves the whole world so the camera ends up at the center, looking straight ahead. After multiplying by it, a point's position is "where it is compared to the camera" instead of "where it is in the room."

```swift
let f = normalize(target - eye)                     // forward
let s = normalize(cross(f, simd_float3(0, 1, 0)))   // right
let u = cross(s, f)                                 // up
return simd_float4x4(
    simd_float4( s.x,  u.x, -f.x, 0),
    simd_float4( s.y,  u.y, -f.y, 0),
    simd_float4( s.z,  u.z, -f.z, 0),
    simd_float4(-dot(s, eye), -dot(u, eye), dot(f, eye), 1)
)
```
The first three lines figure out which way the camera's forward, right, and up are pointing. The matrix is the standard **look-at matrix** from graphics textbooks. The top three rows turn the world so it lines up with the camera, and the last column moves the camera to the center.

Gotcha: `simd_float4x4` is **column-major**, so each `simd_float4` above is a *column* of the matrix, not a row. Textbooks usually write it the other way, flipped diagonally.

Reference: the formula matches Apple's old `GLKMatrix4MakeLookAt` (deprecated now, same math) and the camera chapter on learnopengl.com. Column order: [Apple, simd_float4x4](https://developer.apple.com/documentation/simd/simd_float4x4).

### `projection(aspect:)`: the projection matrix
The **projection matrix** does perspective: it takes points that are already relative to the camera and squeezes far ones toward the middle of the screen, so far things look smaller.

```swift
let f = 1 / tan(fov * 0.5)
return simd_float4x4(
    simd_float4(f / aspect, 0, 0, 0),
    simd_float4(0, f, 0, 0),
    simd_float4(0, 0, far / (near - far), -1),
    simd_float4(0, 0, (far * near) / (near - far), 0)
)
```
- `fov` is the **field of view**, how wide the camera sees top to bottom. 60 degrees looks like a normal lens.
- `aspect` is screen width divided by height, so things don't come out stretched.
- `near` and `far` are the closest and farthest the camera draws. Anything outside that range gets skipped.
- The `-1` in the third column copies the point's distance into a fourth number called **w**. The GPU then divides x and y by w, and that divide is what actually makes far things smaller.

Why this exact version: Metal wants depth to come out between 0 and 1. OpenGL wants -1 to 1, and a lot of tutorials online are OpenGL. This is the Metal version.

Reference: [Apple, Calculating primitive visibility using depth testing](https://developer.apple.com/documentation/metal/calculating-primitive-visibility-using-depth-testing), and the projection setup in Warren Moore's "Metal by Example."

### Checking the math
When the viewer looked weird (section 4), I wanted to rule out these matrices first. A quick test used the exact code from this file, put one point close to the camera and one far away at the same sideways offset, and checked:
- both land in front of the camera (w is positive),
- the close one ends up farther from the center of the screen than the far one (perspective goes the right way),
- depth stays between 0 and 1 and gets bigger with distance.

All three passed, so the math was fine and the problem was somewhere else.

### `viewProjection(aspect:)`
Multiplies projection times view into a single matrix. The shader does `viewProjection * point` once per dot, which goes from "position in the room" straight to "position on screen."

---

## 3. `Renderer.swift`: two modes

```swift
enum Mode {
    case ar(ARSession)
    case viewer(OrbitCamera)
}
```
This is an **enum with associated values**: a `Mode` is either `.ar` holding an `ARSession`, or `.viewer` holding an `OrbitCamera`, and it can only be one of them at a time.

`draw(in:)` checks which one it has:
- `.ar`: same as before. Draw the camera feed, then get the matrix from ARKit's `frame.camera`.
- `.viewer`: skip the camera feed and get the matrix from `camera.viewProjection(aspect:)`.

After that, the dot drawing code is the same for both modes. The only difference is where the matrix came from.

### The grey void
```swift
if case .viewer = mode {
    view.clearColor = MTLClearColor(red: 0.18, green: 0.18, blue: 0.19, alpha: 1)
}
```
The **clear color** is what Metal fills the screen with at the start of every frame before drawing anything. In AR mode you never see it because the camera feed covers everything. In viewer mode there's no camera feed, so the clear color is the background. It's a dark grey with a tiny bit of blue.

Reference: [Apple, MTKView clearColor](https://developer.apple.com/documentation/metalkit/mtkview/clearcolor).

---

## 4. Fixing the "inside out" look

### The problem
The first version of the viewer looked wrong when you rotated a scan. It felt like far dots were getting bigger, or like the scan was inside out.

### What was actually going on
The math was fine (see "Checking the math" above). The problem was that the picture had none of the clues your eyes use to tell what's in front:
1. **No depth buffer.** Dots were drawn in whatever order they were scanned, and each new dot just painted over what was already there. So dots on the back of the object could cover dots on the front.
2. **Every dot was exactly 5 pixels.** In real life close things look bigger. With every dot the same size, close and far looked the same.

Without those clues your brain has to guess which side is in front, and it guesses wrong about half the time. The scan seems to flip, and the far side can look like the near side. It's the same illusion as the Necker cube (the wireframe cube drawing that seems to flip back and forth).

### Fix 1: depth buffer
A **depth buffer** is a hidden image the same size as the screen, but instead of colors it stores "how far away is the thing drawn at this pixel." Before the GPU draws a dot, it checks that number. If something closer is already there, the dot is skipped.

```swift
view.depthStencilPixelFormat = .depth32Float
descriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
```
This gives the view a depth buffer (one 32-bit float per pixel), and tells both pipelines it exists. The camera pipeline needs to know too, because both draw into the same frame, and Metal requires every pipeline in a frame to match it.

```swift
let depthDescriptor = MTLDepthStencilDescriptor()
depthDescriptor.depthCompareFunction = .less
depthDescriptor.isDepthWriteEnabled = true
depthState = device.makeDepthStencilState(descriptor: depthDescriptor)!
```
These are the rules: draw a dot only if it's closer (`.less`) than what's there, and save its depth (`isDepthWriteEnabled`) so dots after it get checked against it. The screen's depth starts at 1.0 every frame (the farthest possible), so the first dot at any pixel always gets drawn.

```swift
encoder.setDepthStencilState(depthState)
```
This turns the rules on right before drawing the dots. The camera feed draws before this line, with Metal's default rules: always draw, never save depth. So in AR mode the camera image doesn't hide any dots, and the dots sort themselves correctly on top of it. Live scanning gets this fix too.

Reference: [Apple, Calculating primitive visibility using depth testing](https://developer.apple.com/documentation/metal/calculating-primitive-visibility-using-depth-testing). That sample sets up a depth buffer with these same calls.

### Fix 2: dots shrink with distance
In `Shaders.metal`:
```metal
out.size = clamp(pointSize.x / pow(out.position.w, pointSize.y), 1.0, 12.0);
```
`out.position.w` is the w from the projection section, which is the dot's distance in front of the camera in metres. Dividing by it makes close dots big and far dots small.

`pointSize` is two numbers the Renderer sends in alongside the matrix (`buffer(2)`):
- `pointSize.x` is the overall size. Bigger means bigger dots everywhere.
- `pointSize.y` is the **falloff**, how fast dots shrink with distance. `pow(w, falloff)` is w raised to that power. At 1 it's plain `size / distance`, which is real perspective: twice as far is half as big. At 2 it's `size / distance²`: twice as far is a quarter as big.

The Renderer picks them per mode:
```swift
if case .viewer = mode {
    pointSize = simd_float2(1.5, 2)
} else {
    pointSize = simd_float2(2.5, 1)
}
```
- **AR mode** keeps real perspective (2.5, falloff 1), so live scanning looks the same as before.
- **Viewer** uses falloff 2. The first version used 1 there too, but across a small object the near and far sides are only a little different in distance, so the dots came out nearly the same size. For a typical scan that was about 7.6px near and 4px far, and on a 3x iPhone screen that's barely noticeable. With falloff 2 it's about 12px near and 3.8px far, so it's easy to see which side is in front. The overall size went down to 1.5 so the middle of the scan stays around the same size (6.5px vs 5.2px).

This isn't physically accurate anymore. It exaggerates depth on purpose to make it easier to read, the same way some 3D tools add fog. Both numbers are guesses to tune by eye: raise the falloff for a bigger near/far difference, raise the size for bigger dots overall.

`clamp` keeps every dot between 1 and 12 pixels, so a dot right up against the camera doesn't fill the screen and a far one doesn't disappear. With falloff 2 the closest dots of a scan usually hit the 12 cap.

`setVertexBytes(&pointSize, ...)` sends the two numbers the same way the matrix gets sent, since they're tiny.

The same formula works in AR mode, because ARKit's projection matrix also puts the distance in w.

Reference: `[[point_size]]` comes from the [Metal Shading Language spec](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf), section on vertex function outputs. Dividing size by w is the usual way to make points scale with perspective.

### If it still looks ambiguous
The next easy step would be shading dots darker the farther away they are (called depth fog). Point cloud tools like CloudCompare use tricks like that. I didn't add it yet, since the two fixes above might be enough.

---

## 5. `ScanViewerView.swift`

### What it does
The screen for one saved scan.

### Why it uses `UIViewRepresentable`
SwiftUI doesn't come with a Metal view. **`UIViewRepresentable`** is Apple's way of putting an older UIKit view inside SwiftUI. `ARScanView.swift` already does this for the live scan screen, so this file follows the same pattern, just without ARKit.

An **`MTKView`** is Apple's ready-made Metal view. It's a normal `UIView` that calls `draw(in:)` on its delegate about 60 times a second.

Reference: [Apple, Interfacing with UIKit](https://developer.apple.com/tutorials/swiftui/interfacing-with-uikit).

### `makeUIView(context:)`
SwiftUI calls this once to build the view. It:
1. makes the `MTKView`,
2. makes an `OrbitCamera` and a `Renderer` in `.viewer` mode,
3. loads the scan from disk, gives the points to the renderer, and calls `camera.frame(points:)` so it opens aimed at the scan,
4. adds the three gestures.

### Gestures
- one-finger drag (`UIPanGestureRecognizer`, max 1 touch): **orbit**
- two-finger drag (`UIPanGestureRecognizer`, exactly 2 touches): **pan**
- pinch (`UIPinchGestureRecognizer`): **zoom**

Each handler reads how far your finger moved, then resets that back to zero so the next update only gets the new movement. That's what `setTranslation(.zero, ...)` and `g.scale = 1` are for.

### Orbit direction, Blender style
```swift
let dx = Float(-t.x) * 0.01
let dy = Float(t.y) * 0.01
camera.orbit(dx: dx, dy: dy)
```
The first version had these signs the other way around. That moved the camera with your finger, so the scan turned against your finger, opposite of Blender and most 3D apps. Your brain expects to be grabbing the surface in front, so that made it really easy to lose track of which side was facing you.

Now the side of the scan facing you moves with your finger, like you're spinning the object. Drag right and the front moves right. Drag down and the front tips down, so you end up looking more at the top.

The code still moves the camera, not the points. Turning the object one way and circling the camera the other way look exactly the same on screen. Moving the camera means the points never get changed, and only the four camera numbers change.

To check the signs, a quick test used the same math: put a point on the front of the scan, fake a drag right and a drag down, and see which way the point moved on screen. It moved right and down, so the front follows the finger.

Two-finger pan already slid the scene with your fingers, so it didn't change. Pinch was already right too (spreading your fingers zooms in).

```swift
let k = camera.distance * 0.002
camera.pan(dx: Float(-t.x) * k, dy: Float(t.y) * k)
```
Pan speed is multiplied by the distance. Zoomed in close, a drag should move the scene a little. Zoomed way out, the same drag should move it a lot more. 0.002 and the 0.01 for orbit are guesses to tune by eye.

Reference: [Apple, UIGestureRecognizer](https://developer.apple.com/documentation/uikit/uigesturerecognizer).

### Reset view button
There's a crosshair button (`scope` icon) at the top right of the nav bar. If you get lost or bump the scan off center, tap it and the view goes back to how it was when the scan opened.

```swift
func resetView() {
    guard let camera, let renderer else { return }
    camera.frame(points: renderer.points)
}
```
It just runs `frame(points:)` again with the points the renderer already has. That re-centers, re-fits the distance, and puts the angle back to the start, which undoes orbiting, panning, and zooming all at once. A quick test checked that dragging, panning, and zooming a camera and then calling `frame` again gives exactly the same matrix as a fresh camera.

How the button reaches the camera: the camera lives in the Coordinator, so the SwiftUI button needs a way to get to it. `ScanViewerView` makes the Coordinator itself, keeps it in `@State`, and passes it into `ScanViewerMTK`. Then `makeCoordinator` returns that same one instead of making a new one. It's the same trick `ContentView` uses so its buttons can reach `ARScanView`'s coordinator. `@State` keeps the same Coordinator around when SwiftUI redraws the view.

The button goes in `.toolbar` with `placement: .topBarTrailing`, which is SwiftUI's standard spot for buttons in the nav bar, next to the title.

Reference: [Apple, Toolbars](https://developer.apple.com/documentation/swiftui/toolbars).

### `updateUIView` is empty
SwiftUI calls it when SwiftUI state changes. Nothing in this view uses SwiftUI state. The camera lives in the Coordinator and the MTKView redraws on its own every frame, so there's nothing for it to do.

---

## 6. `ScanLibraryView.swift`

### `NavigationLink`
```swift
NavigationLink {
    ScanViewerView(url: url)
} label: { ... }
```
A **`NavigationLink`** is a row or button that opens a new screen when you tap it, with a back button to return. It only works inside a **`NavigationStack`**, which is the thing that keeps track of the screens you've opened. `ContentView` provides that.

Reference: [Apple, NavigationStack](https://developer.apple.com/documentation/swiftui/navigationstack).

### Swipe to delete
```swift
.onDelete { indexSet in
    for i in indexSet { try? ScanStore.delete(scans[i]) }
    scans.remove(atOffsets: indexSet)
}
```
**Swipe to delete** is the usual iOS thing where you swipe a row left and a red Delete button shows up. In SwiftUI you just add `.onDelete` and the gesture comes for free. It hands over which rows were swiped. The code deletes those files, then removes them from the list on screen.

Reference: [Apple, onDelete(perform:)](https://developer.apple.com/documentation/swiftui/foreach/ondelete(perform:)).

### Smaller bits
- `ContentUnavailableView` is SwiftUI's built-in "nothing here yet" screen.
- `@State var scans` is the list on screen. `.onAppear` reloads it from disk each time the screen shows up.

---

## 7. `ContentView.swift`

- Everything is now inside a `NavigationStack`, so the Library button can open the library screen.
- **Library button** (top left): a `NavigationLink` with the same glass style as Reset.
- **Save button** (top right, next to Reset): only shows when not recording. Tapping it calls `ScanStore.save(coordinator.points)` and the icon turns into a checkmark for 1.5 seconds. `lastSaveTick` remembers when you saved, and `DispatchQueue.main.asyncAfter` switches the icon back afterward.

Why Save doesn't hide when there are 0 points: the Coordinator is a class, and SwiftUI only redraws when its own `@State` changes. It doesn't notice changes inside a regular class. If the button only showed when there were points, SwiftUI wouldn't know to check again as points came in. So the button just shows whenever you're stopped. Saving with nothing scanned makes an empty file you can swipe away.

Reference: [Apple, Managing model data in your app](https://developer.apple.com/documentation/swiftui/managing-model-data-in-your-app).

---

## 8. `ARScanView.swift`

```swift
private(set) var points: [simd_float3] = []
```
This used to be `private`. `private(set)` means other code can read it, but only this class can change it. The Save button needs to read it, and only the scanning code should ever write it.

Reference: [Swift book, Access Control](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/accesscontrol/).

---

## Start to finish: tapping a saved scan

1. `NavigationLink` opens `ScanViewerView(url:)`.
2. SwiftUI calls `makeUIView`, which makes an `MTKView`, an `OrbitCamera`, and a `Renderer` in `.viewer` mode. The renderer adds a depth buffer to the view.
3. `ScanStore.load(url)` reads the bytes and turns them back into `[simd_float3]`.
4. `camera.frame(points:)` aims at the middle of the scan and backs up to fit it.
5. `view.delegate = renderer`, so the MTKView starts calling `draw(in:)` about 60 times a second.
6. Each frame, the screen gets filled with grey and depth gets reset to 1.0.
7. The renderer asks the camera for `viewProjection(aspect:)`.
8. The points get copied to the GPU, depth testing turns on, and `drawPrimitives(type: .point, ...)` runs `pointVertex` once per dot.
9. `pointVertex` multiplies the dot by the matrix to get its screen position, then sets its size from its distance.
10. The GPU skips any dot that has something closer already in front of it, and `pointFragment` colors the rest cyan.

Dragging a finger runs `camera.orbit`, which changes yaw and pitch. The next frame gets a new matrix, every dot lands somewhere new, and the scan looks like it rotated.

---

## Left out on purpose

- Thumbnails in the list. Date and point count are enough for now.
- Renaming or tagging scans.
- OBJ/STL export. That's the meshing milestone.
- iCloud or Files app sharing.
- A version number in the file format. If the format ever changes I'll add one then.
- Depth fog (see section 4).
