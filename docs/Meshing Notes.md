# Meshing Notes

How turning a scan's recorded frames into a mesh works, right on the phone. TSDF (M1), marching cubes (M2), cleanup (M3), the viewer and export (M4). Code's in `Frames.swift`, `ICP.swift`, `TSDF.swift`, `MarchingCubes.swift`, `MeshFile.swift`, plus the buttons in `ScanViewerView.swift` and the drawing in `Renderer.swift` / `Shaders.metal`. `tools/make_mesh.py` is the same thing on the Mac with Open3D, I used it as the answer key. Same as the other notes, anything that isn't normal Swift gets explained where it shows up, with where it came from.

---

## Running it

On the phone: open a scan from the library, tap Make mesh. Only shows up on scans that have a `.frames` file (anything from the frame recorder on). Takes ~10s on the fan scan. Has to be a Release build, Debug took like 20 min (see the speed section). Switch for ICP is right above the button, off by default.

On the Mac:

```
./tools/mesh_check.sh test                        # fake data checks
./tools/mesh_check.sh run X.frames out            # meshes a real recording, makes out.obj/.stl/.scan
./tools/mesh_check.sh run X.frames out icp        # same with ICP
python3 tools/make_mesh.py X.frames out           # Open3D version, ICP on unless --no-icp
```

`mesh_check.sh` builds the same Swift files the app uses with `swiftc`, so I could test them without the phone. That's why the meshing files only use Foundation and simd, no ARKit.

---

## 1. Reading the frames (`Frames.swift`)

Same layout as FrameRecorder.swift writes and `load_frames` in rebuild_scan.py reads. Opens the file with `.alwaysMapped` so the phone doesn't read 300MB into memory all at once, it pulls in pieces as they get used. Only whole chunks get read, so if the app died mid write the cut off last frame just gets skipped.

`cameraPoints` is the same pixel to point math as ARScanView and `camera_points` in Python, same filters (`.high`, 15-80cm, skip 12px around the edge). Checked it against Python on a real recording, same frame count and same points down to the last digit.

Reference: Apple docs, `Data.ReadingOptions.alwaysMapped`

---

## 2. TSDF (`TSDF.swift`)

**TSDF** (truncated signed distance function) is how all the frames get squashed into one surface. Space gets cut into 3mm cubes (**voxels**). Every voxel keeps a number for how far it is in front of the surface (+) or behind it (-). Every frame that sees a voxel votes, and the voxel keeps the running average. The surface is wherever the number flips from + to -.

Why it's better than just piling up points: a spot seen 50 times gets 50 votes averaged together, so the fuzz averages out and stray bad readings get outvoted.

How one frame votes (`integrate`):
- for each voxel, move its middle into the camera's space and find which depth pixel it lands on (the opposite of `cameraPoints`)
- **sdf** = that pixel's depth minus how far away the voxel is. + means the voxel is in front of the surface, - means behind
- **truncated**: only voxels within 1.2cm (`trunc`) of the surface get a vote. way behind the surface the camera can't actually see anything, so those get skipped. the vote is `sdf / trunc` capped at 1
- running average with weight 1 per frame: `new = (old * weight + vote) / (weight + 1)`
- the distance gets stretched a bit for pixels off to the side (`sqrt(1 + rx² + ry²)`) since depth is straight ahead distance but the vote should be along the ray. Open3D does the same

Only voxels near a surface get stored, in **blocks** of 16x16x16 in a dictionary, so empty air doesn't eat memory. A frame only touches blocks within 1.2cm of one of its depth points. Started with 8x8x8 blocks but 16 is Open3D's default and matched make_mesh.py way closer (3.7% of vertices more than 1mm off down to 1.3%), since it changes which voxels get a vote.

Blocks don't share anything so they get split over all the CPU cores with `DispatchQueue.concurrentPerform`. `Block` is marked `@unchecked Sendable`, that's just telling Swift it's ok to hand a block to another thread, it can't check that itself.

References: Curless and Levoy, "A Volumetric Method for Building Complex Models from Range Images" (1996), the original TSDF idea. Newcombe et al., "KinectFusion" (2011), the truncated running average version. [Open3D, ScalableTSDFVolume](http://www.open3d.org/docs/release/python_api/open3d.pipelines.integration.ScalableTSDFVolume.html). Apple docs, `DispatchQueue.concurrentPerform(iterations:execute:)`

---

## 3. Marching cubes (`MarchingCubes.swift`)

Turns the TSDF into triangles. Looks at every little box made by 8 neighboring voxel middles. Each corner is either + or -, so there's 2^8 = 256 patterns. Two lookup tables say what to do for each one:
- `edgeTable`: which of the box's 12 edges the surface crosses (where one end is + and the other is -)
- `triTable`: how to connect those crossings into triangles, 3 edge numbers per triangle

Where exactly on an edge the surface crosses: slide along it to where the value hits 0, `t = a / (a - b)`.

Other stuff:
- if any corner was never seen by a frame (weight 0) the box gets skipped, an unseen corner doesn't mean anything
- boxes at the edge of a block reach into the next blocks over, so it grabs those first
- neighboring boxes share edges, so each edge's vertex only gets made once (`vertexOnEdge`), otherwise there'd be duplicate corners everywhere
- the tables wind triangles facing the - side, so the corner order gets flipped to face + (toward the camera, the outside). Open3D flips it the same way

Tables are copied from Paul Bourke's page, pulled with a script and checked that the two tables agree with each other for all 256 patterns.

References: Lorensen and Cline, "Marching Cubes: A High Resolution 3D Surface Construction Algorithm" (1987). [Paul Bourke, Polygonising a scalar field](http://paulbourke.net/geometry/polygonise/)

---

## 4. ICP (`ICP.swift`), off by default

Straight port of `icp` / `line_up` from rebuild_scan.py, same settings, see Rebuild and ICP Notes for how it works. What's different in Swift:
- **no k-d tree**, so `PointGrid` sorts points into 1cm cubes and only checks the cubes around a point, going out a shell at a time until it's sure it found the closest one
- **normals** come from the closed form 3x3 eigenvalue formula instead of `eigh`. smallest eigenvalue from a `cos()`, then the normal is perpendicular to the rows of (C - λI), so cross two of them
- **6x6 solve** is plain Gaussian elimination, the same thing you'd do by hand in linear algebra
- the 5mm averaging adds each frame in as it goes instead of redoing all of it every 10 frames, comes out the same just faster

Left out 55 frames vs Python's 57 on the same recording, close enough.

**Why it's off:** it helped on the ceiling corners (11/17) but made the tower fan worse. Without ICP the fan's outline came out clean, with it the outline came out ~1.5cm bigger plus a ghost flap down the side. A corner has 3 big flat surfaces facing different ways so a frame only fits one way. The fan's mostly floor plus a skinny roundish post, the floor only pins down up/down, so ICP can slide frames the wrong way and it still kinda fits. ARKit tracked the fan fine anyway so there wasn't much to fix.

References: [Wikipedia, Eigenvalue algorithm](https://en.wikipedia.org/wiki/Eigenvalue_algorithm) (3x3 symmetric matrices part). [Wikipedia, Gaussian elimination](https://en.wikipedia.org/wiki/Gaussian_elimination)

---

## 5. Dropping loose pieces (`droppingSmallPieces`)

The fan mesh came out in 662 separate pieces. One big one with 95% of the triangles and a bunch of little blobs, other stuff in the room barely seen and noise. So after meshing, anything under 5% of the biggest piece's triangles gets dropped. 5% is a guess, the fan's blobs were all 1.2% or less.

Finding pieces uses **union find**. Every corner starts as its own group, every triangle merges its 3 corners' groups. Whatever's in the same group at the end is one connected piece. Then the kept triangles' corners get renumbered so there's no gaps.

Reference: [Wikipedia, Disjoint-set data structure](https://en.wikipedia.org/wiki/Disjoint-set_data_structure)

---

## 6. Saving and exporting (`MeshFile.swift`)

- **OBJ** is plain text, a `v x y z` line per corner and an `f a b c` line per triangle. corner numbers start at 1 in the file, not 0
- **STL** (binary) is an 80 byte header, triangle count, then each triangle's normal and 3 corners. no shared corners, every triangle carries its own
- both saved next to the scan (same name, `.obj` / `.stl`), atomic writes so cancelling never leaves half a file. deleting a scan deletes them too
- units are meters, same as ARKit
- the export button is a SwiftUI `ShareLink` with both files, so AirDrop, Files, whatever

References: [Wikipedia, Wavefront .obj file](https://en.wikipedia.org/wiki/Wavefront_.obj_file), [Wikipedia, STL (file format)](https://en.wikipedia.org/wiki/STL_(file_format)). Apple docs, `ShareLink`

---

## 7. The buttons (`ScanViewerView.swift`)

Make mesh runs in `Task.detached` so it's on a background thread, otherwise the screen freezes the whole time. Progress updates hop back to the main thread since that's the only place the screen can change. Backing out of the viewer cancels it (`Task.checkCancellation`), and it throws instead of handing back half a mesh so nothing half done gets saved.

The meshing types are marked `nonisolated`. The project's set to run everything on the main thread by default (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), without that the mesh would build on the main thread anyway.

Remesh runs it all again and replaces the files, Show points / Show mesh flips between the original scan and the mesh. The ICP switch is `@AppStorage` so it stays how you left it.

References: Apple docs, `Task.detached`, `@AppStorage`

---

## 8. Drawing the mesh (`Renderer.swift`, `Shaders.metal`)

Gets copied to the GPU once when it's set instead of every frame like the points, since it's big. `drawIndexedPrimitives` draws triangles from the corner list plus a list of 3 corner numbers per triangle. Culling's off so you can see a wall from behind too.

Shading without storing normals: `dfdx` / `dfdy` in the fragment shader are how much the world position changes to the next pixel over and down. Both lie flat on the triangle, so crossing them gives which way it faces. Brighter the more it faces a fixed light, `abs()` so both sides get lit. That's also why each triangle shows up as its own flat facet.

**Found this out from a bug:** first version had huge spikes fanning out from one spot. `SIMD3<UInt32>` gets padded out to 4 numbers (16 bytes) but the GPU reads corner numbers 3 at a time with no gaps, so it read the padding as corner 0. Same padding thing as `simd_float3` in ScanStore. Fix is copying them into a plain `[UInt32]` first.

References: Apple docs, `MTLRenderCommandEncoder.drawIndexedPrimitives`, Metal Shading Language Specification (`dfdx`, `dfdy`)

---

## Speed

Debug builds turn off Swift's optimizer, and this is all tiny math and dictionary lookups in loops, which is the worst case for that. First 150 frames of a recording on the Mac: 3.3s optimized vs 431s Debug, ~130x. Xcode's Run uses Debug by default and the app on the phone stays whatever Xcode last built, even opening it from the home screen. Fix is Edit Scheme > Run > Build Configuration > Release.

---

## Checking it

`./tools/mesh_check.sh test` runs fake data with known answers:
- fake corner where ARKit's pose drifted 1.5cm halfway through, ICP has to get it back within 2mm
- fake flat wall 50cm away, the mesh has to come out flat at 50cm and facing the camera
- a ball written straight into the TSDF, has to come out closed (every triangle edge shared by exactly 2 triangles), 5cm radius, facing out
- a big ball and a tiny one, cleanup has to drop the tiny one and keep the big one whole

---

## Results (12/1)

Against make_mesh.py on the same recording (1270 frames):

| | ICP off | ICP on |
|---|---|---|
| vertices within 1mm of Python's | ~99% | most within ~1mm, 5-8% off by 1cm+ |
| time on the Mac, Swift | | 30s |
| time on the Mac, Python | | 84s |

ICP on doesn't match as well since each frame gets lined up against the ones before it, so 2 frames being different snowballs. Didn't dig further since ICP's off now.

Fan scan (729 frames): ~10s on the phone in Release. 662 pieces down to 6 after cleanup, ghost flap gone with ICP off.
