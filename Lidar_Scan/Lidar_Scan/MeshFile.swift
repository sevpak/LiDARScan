//
//  MeshFile.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import Foundation
import simd

// saving meshes as OBJ and STL so Blender / SolidWorks can open them, and
// reading our own OBJ back for the viewer. units are meters
nonisolated enum MeshFile {
    // OBJ is plain text: a "v x y z" line per vertex, then an "f a b c" line
    // per triangle. vertex numbers in f lines start at 1, not 0
    static func writeOBJ(_ mesh: Mesh, to url: URL) throws {
        var text = ""
        text.reserveCapacity(mesh.vertices.count * 30 + mesh.triangles.count * 25)
        for v in mesh.vertices { text += "v \(v.x) \(v.y) \(v.z)\n" }
        for t in mesh.triangles { text += "f \(t.x + 1) \(t.y + 1) \(t.z + 1)\n" }
        // atomic so a cancelled or crashed save never leaves half a file
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // binary STL: 80 byte header, triangle count, then per triangle a
    // normal + 3 corners as floats and 2 unused bytes. STL has no shared
    // vertices, every triangle carries its own corners
    static func writeSTL(_ mesh: Mesh, to url: URL) throws {
        var data = Data(count: 80)
        var count = UInt32(mesh.triangles.count)
        data.append(Data(bytes: &count, count: 4))
        data.reserveCapacity(84 + mesh.triangles.count * 50)
        for t in mesh.triangles {
            let a = mesh.vertices[Int(t.x)], b = mesh.vertices[Int(t.y)], c = mesh.vertices[Int(t.z)]
            let n = simd_normalize(simd_cross(b - a, c - a))
            var floats = [n, a, b, c].flatMap { [$0.x, $0.y, $0.z] }
            // a sliver triangle has no real normal, 0 is allowed
            if n.x.isNaN { floats[0] = 0; floats[1] = 0; floats[2] = 0 }
            floats.withUnsafeBytes { data.append(contentsOf: $0) }
            data.append(contentsOf: [0, 0])
        }
        try data.write(to: url, options: .atomic)
    }

    // only reads what writeOBJ writes, not every OBJ out there
    static func readOBJ(_ url: URL) throws -> Mesh {
        var mesh = Mesh()
        let text = try String(contentsOf: url, encoding: .utf8)
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            if parts.count == 4 && parts[0] == "v" {
                mesh.vertices.append(simd_float3(Float(parts[1]) ?? 0, Float(parts[2]) ?? 0, Float(parts[3]) ?? 0))
            } else if parts.count == 4 && parts[0] == "f" {
                mesh.triangles.append(SIMD3((UInt32(parts[1]) ?? 1) - 1, (UInt32(parts[2]) ?? 1) - 1, (UInt32(parts[3]) ?? 1) - 1))
            }
        }
        return mesh
    }
}

// the whole thing, start to finish, same steps as tools/make_mesh.py. slow,
// so run it off the main thread. progress gets the step's name and 0 to 1
nonisolated enum MeshBuilder {
    // useICP is off by default: it helped on room corners but made the fan
    // scan worse, a narrow object on a big floor doesn't give it enough to
    // grab onto. without it every frame just uses ARKit's pose
    static func build(from framesURL: URL, useICP: Bool = false,
                      progress: (String, Double) -> Void = { _, _ in }) throws -> Mesh {
        progress("Loading frames", 0)
        let frames = try Frames.load(framesURL)
        var poses = frames.map(\.pose)
        var keep = [Bool](repeating: true, count: frames.count)
        if useICP {
            (poses, keep) = ICP.lineUp(frames) { progress("Lining up frames", $0) }
        }
        // leaving the viewer cancels the job. throws instead of handing back
        // half a mesh, so nothing half done gets saved
        try Task.checkCancellation()
        let volume = TSDFVolume()
        for i in frames.indices where keep[i] {
            try Task.checkCancellation()
            volume.integrate(frames[i], pose: poses[i])
            progress("Fusing frames", Double(i + 1) / Double(frames.count))
        }
        try Task.checkCancellation()
        progress("Making triangles", 1)
        return volume.extractMesh().droppingSmallPieces()
    }
}
