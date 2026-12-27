// checks for the meshing code, built and run on the Mac by mesh_check.sh.
// "test" runs the fake data checks, or give it a .frames file and an output
// name to mesh a real recording

import Foundation
import simd

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FAIL: \(what)"); exit(1) }
}

@main
struct MeshCheck {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "load" {
            // numbers to line up against rebuild_scan.py's loader
            let frames = try Frames.load(URL(fileURLWithPath: args[2]))
            let pts = Frames.cameraPoints(frames[0])
            print(frames.count, pts.count, Frames.cameraPoints(frames[0], stride: 4).count, pts[0], pts[1])
        } else if args.count == 2 && args[1] == "test" {
            testICP()
            testFlatWall()
            testSphere()
            testSmallPieces()
            try testMeshFiles()
            print("ok")
        } else if args.count == 4 && args[1] == "noicp" {
            // TSDF on ARKit's poses only, to check it against make_mesh.py --no-icp
            let frames = try Frames.load(URL(fileURLWithPath: args[2]))
            let volume = TSDFVolume()
            for f in frames { volume.integrate(f, pose: f.pose) }
            let mesh = volume.extractMesh()
            print(mesh.vertices.count, "vertices")
            try mesh.vertices.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(fileURLWithPath: args[3] + ".scan"))
        } else if args.count == 3 && args[1] == "mem" {
            // memory after each step, to see what's big
            let frames = try Frames.load(URL(fileURLWithPath: args[2]))
            print("loaded:", footprintMB(), "MB")
            let volume = TSDFVolume()
            for f in frames { volume.integrate(f, pose: f.pose) }
            print("fused: \(volume.blocks.count) blocks,", footprintMB(), "MB")
            let mesh = volume.extractMesh()
            print("extracted:", footprintMB(), "MB,", mesh.vertices.count, "vertices")
            let clean = mesh.droppingSmallPieces()
            print("cleaned:", footprintMB(), "MB,", clean.vertices.count, "vertices")
        } else if (args.count == 4 || args.count == 5) && args[1] == "run" {
            try run(URL(fileURLWithPath: args[2]), out: args[3], useICP: args.count == 5 && args[4] == "icp")
        } else {
            print("usage: mesh_check.sh test | load X.frames | run X.frames out [icp] | noicp X.frames out")
        }
    }
}

// the same steps the app does, timed. writes out.obj, out.stl, and out.scan
// (just the vertices) so measure_scan.py can compare it with make_mesh.py
func run(_ url: URL, out: String, useICP: Bool) throws {
    let start = Date()
    var step = ""
    var t = Date()
    let mesh = try MeshBuilder.build(from: url, useICP: useICP) { name, _ in
        if name != step {
            if !step.isEmpty { print(step, String(format: "%.1fs", Date().timeIntervalSince(t))) }
            step = name
            t = Date()
        }
    }
    print(step, String(format: "%.1fs", Date().timeIntervalSince(t)))
    print("\(mesh.vertices.count) vertices, \(mesh.triangles.count) triangles,", String(format: "%.1fs total", Date().timeIntervalSince(start)))
    try MeshFile.writeOBJ(mesh, to: URL(fileURLWithPath: out + ".obj"))
    try MeshFile.writeSTL(mesh, to: URL(fileURLWithPath: out + ".stl"))
    try mesh.vertices.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(fileURLWithPath: out + ".scan"))
}

// fake corner (floor + 2 walls) seen from 12 spots. ARKit's pose for the
// second half is off by 1.5cm, ICP should pull it back
func fakeCornerFrames() -> [RecordedFrame] {
    let w = 256, h = 192
    let K = simd_float3x3(columns: (SIMD3(200, 0, 0), SIMD3(0, 200, 0), SIMD3(128, 96, 1)))
    var frames: [RecordedFrame] = []
    for i in 0..<12 {
        // camera at (x, 0.3, 0.3) looking down the -z axis, tilted down a bit.
        // corner surfaces: floor y=0, back wall z=-0.3, side wall x=-0.25
        let x = -0.05 + Float(i) * 0.01
        let tilt = simd_float4x4(simd_quatf(angle: -0.5, axis: SIMD3(1, 0, 0)))
        var pose = tilt
        pose.columns.3 = SIMD4(x, 0.3, 0.3, 1)
        var depth = [Float](repeating: 0, count: w * h)
        for py in 0..<h {
            for px in 0..<w {
                // ray through the pixel middle in ARKit camera space
                let dirCam = SIMD3((Float(px) + 0.5 - 128) / 200, -(Float(py) + 0.5 - 96) / 200, -1)
                let o = simd_make_float3(pose.columns.3)
                let dir = simd_make_float3(pose * SIMD4(dirCam, 0))
                var best = Float.infinity
                for (axis, value) in [(1, Float(0)), (2, Float(-0.3)), (0, Float(-0.25))] {
                    let t = (value - o[axis]) / dir[axis]
                    if t > 0 && t < best { best = t }
                }
                depth[py * w + px] = best  // depth = distance along -z, and dirCam.z is -1
            }
        }
        if i >= 6 { pose.columns.3.x += 0.015 }  // ARKit drifted
        frames.append(RecordedFrame(pose: pose, intrinsics: K, width: w, height: h,
                                    depth: depth, confidence: [UInt8](repeating: 2, count: w * h)))
    }
    return frames
}

func testICP() {
    let frames = fakeCornerFrames()
    let (poses, keep) = ICP.lineUp(frames)
    check(keep.allSatisfy { $0 }, "all frames kept")
    for i in 6..<12 {
        let off = poses[i].columns.3.x - frames[i].pose.columns.3.x
        check(abs(off + 0.015) < 0.002, "frame \(i) pulled back 1.5cm, got \(off)")
    }
}

// flat wall 50cm in front of the camera seen from 3 spots sliding sideways,
// same as make_mesh.py --test. should come out flat at 50cm, facing the camera
func testFlatWall() {
    let w = 256, h = 192
    let K = simd_float3x3(columns: (SIMD3(200, 0, 0), SIMD3(0, 200, 0), SIMD3(128, 96, 1)))
    let volume = TSDFVolume()
    for x: Float in [-0.05, 0, 0.05] {
        var pose = matrix_identity_float4x4
        pose.columns.3.x = x
        let f = RecordedFrame(pose: pose, intrinsics: K, width: w, height: h,
                              depth: [Float](repeating: 0.5, count: w * h),
                              confidence: [UInt8](repeating: 2, count: w * h))
        volume.integrate(f, pose: pose)
    }
    let mesh = volume.extractMesh()
    let zs = mesh.vertices.map(\.z)
    check(zs.count > 1000, "wall has vertices, got \(zs.count)")
    check(zs.allSatisfy { abs($0 + 0.5) < 0.002 }, "wall flat at 50cm, got \(zs.min()!)...\(zs.max()!)")
    // ARKit camera looks down -z, so the side facing it is +z
    for t in mesh.triangles.prefix(100) {
        let a = mesh.vertices[Int(t.x)], b = mesh.vertices[Int(t.y)], c = mesh.vertices[Int(t.z)]
        check(simd_cross(b - a, c - a).z > 0, "triangles face the camera")
    }
}

// a ball written straight into the volume. a closed surface means every
// triangle edge is shared by exactly 2 triangles, so any hole or bad table
// entry shows up. radius 5cm crosses lots of block borders
func testSphere() {
    let volume = TSDFVolume()
    let center = simd_float3(0.011, -0.007, 0.003)  // off grid on purpose
    volume.fill(min: center - 0.07, max: center + 0.07) { simd_distance($0, center) - 0.05 }
    let mesh = volume.extractMesh()
    var edges: [SIMD2<UInt32>: Int] = [:]
    for t in mesh.triangles {
        for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
            edges[SIMD2(min(a, b), max(a, b)), default: 0] += 1
        }
    }
    check(!mesh.triangles.isEmpty, "sphere has triangles")
    check(edges.values.allSatisfy { $0 == 2 }, "sphere closed, bad edges \(edges.values.filter { $0 != 2 }.count)")
    let r = mesh.vertices.map { simd_distance($0, center) }
    check(r.allSatisfy { abs($0 - 0.05) < 0.002 }, "sphere radius 5cm, got \(r.min()!)...\(r.max()!)")
    // outward facing: normal points away from the middle
    for t in mesh.triangles.prefix(200) {
        let a = mesh.vertices[Int(t.x)], b = mesh.vertices[Int(t.y)], c = mesh.vertices[Int(t.z)]
        check(simd_dot(simd_cross(b - a, c - a), a - center) > 0, "sphere triangles face out")
    }
}

// a big ball and a tiny one off to the side, like a stray blob in a scan.
// the cleanup should drop the tiny one and leave the big one whole
func testSmallPieces() {
    let volume = TSDFVolume()
    let big = simd_float3(0, 0, 0), small = simd_float3(0.3, 0, 0)
    volume.fill(min: big - 0.07, max: big + 0.07) { simd_distance($0, big) - 0.05 }
    volume.fill(min: small - 0.03, max: small + 0.03) { simd_distance($0, small) - 0.01 }
    let before = volume.extractMesh()
    let after = before.droppingSmallPieces()
    check(before.vertices.contains { simd_distance($0, small) < 0.02 }, "tiny ball there before")
    check(!after.vertices.contains { simd_distance($0, small) < 0.02 }, "tiny ball gone after")
    check(after.vertices.allSatisfy { abs(simd_distance($0, big) - 0.05) < 0.002 }, "only the big ball left")
    // every triangle still points at real vertices after renumbering
    check(after.triangles.allSatisfy { max($0.x, $0.y, $0.z) < UInt32(after.vertices.count) }, "triangles renumbered")
    check(after.triangles.count > before.triangles.count / 2, "big ball kept")
}

// save the ball as OBJ and STL and read the OBJ back. the files get written
// in pieces now (big meshes ran out of memory), so check nothing got lost
// at the piece boundaries
func testMeshFiles() throws {
    let volume = TSDFVolume()
    volume.fill(min: SIMD3(repeating: -0.07), max: SIMD3(repeating: 0.07)) { simd_length($0) - 0.05 }
    let mesh = volume.extractMesh()
    let dir = FileManager.default.temporaryDirectory
    let obj = dir.appendingPathComponent("check.obj"), stl = dir.appendingPathComponent("check.stl")
    try MeshFile.writeOBJ(mesh, to: obj)
    try MeshFile.writeSTL(mesh, to: stl)
    let back = try MeshFile.readOBJ(obj)
    check(back.triangles == mesh.triangles, "obj triangles come back the same")
    check(back.vertices.count == mesh.vertices.count, "obj vertex count")
    check(zip(back.vertices, mesh.vertices).allSatisfy { simd_distance($0, $1) < 1e-6 }, "obj vertices come back the same")
    let size = try FileManager.default.attributesOfItem(atPath: stl.path)[.size] as! Int
    check(size == 84 + 50 * mesh.triangles.count, "stl is 84 + 50 bytes per triangle, got \(size)")
}

// how much memory this process is using right now, the same number iOS
// kills apps over (phys_footprint)
func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Int(info.phys_footprint) / 1_000_000
}
