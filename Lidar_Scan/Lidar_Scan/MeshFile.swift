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
        let out = try ChunkWriter(url)
        for v in mesh.vertices { try out.write(Data("v \(v.x) \(v.y) \(v.z)\n".utf8)) }
        for t in mesh.triangles { try out.write(Data("f \(t.x + 1) \(t.y + 1) \(t.z + 1)\n".utf8)) }
        try out.finish()
    }

    // binary STL: 80 byte header, triangle count, then per triangle a
    // normal + 3 corners as floats and 2 unused bytes. STL has no shared
    // vertices, every triangle carries its own corners
    static func writeSTL(_ mesh: Mesh, to url: URL) throws {
        let out = try ChunkWriter(url)
        var count = UInt32(mesh.triangles.count)
        try out.write(Data(count: 80) + Data(bytes: &count, count: 4))
        for t in mesh.triangles {
            let a = mesh.vertices[Int(t.x)], b = mesh.vertices[Int(t.y)], c = mesh.vertices[Int(t.z)]
            let n = simd_normalize(simd_cross(b - a, c - a))
            var floats = [n, a, b, c].flatMap { [$0.x, $0.y, $0.z] }
            // a sliver triangle has no real normal, 0 is allowed
            if n.x.isNaN { floats[0] = 0; floats[1] = 0; floats[2] = 0 }
            try out.write(floats.withUnsafeBytes { Data($0) } + Data([0, 0]))
        }
        try out.finish()
    }

    // only reads what writeOBJ writes, not every OBJ out there. goes through
    // the raw bytes instead of turning the file into one big String and
    // splitting it, a big mesh's OBJ is 700MB+ of text and that ran out of
    // memory. strtof / strtoul are C's "read a number starting here", they
    // stop at the space or newline after it and say where they stopped
    static func readOBJ(_ url: URL) throws -> Mesh {
        var data = try Data(contentsOf: url, options: .alwaysMapped)
        // the number readers need something that isn't a digit at the end so
        // they don't run off the end of the file. ours always end in a newline
        if data.last != UInt8(ascii: "\n") { data.append(UInt8(ascii: "\n")) }
        var mesh = Mesh()
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: CChar.self)
            guard let base = bytes.baseAddress else { return }
            let end = base + bytes.count
            var p = base
            while p < end {
                let kind = p.pointee
                if (kind == CChar(UInt8(ascii: "v")) || kind == CChar(UInt8(ascii: "f"))) && p[1] == CChar(UInt8(ascii: " ")) {
                    var at: UnsafeMutablePointer<CChar>? = UnsafeMutablePointer(mutating: p + 2)
                    if kind == CChar(UInt8(ascii: "v")) {
                        var xyz = simd_float3()
                        for k in 0..<3 { xyz[k] = strtof(at!, &at) }
                        mesh.vertices.append(xyz)
                    } else {
                        var abc = SIMD3<UInt32>()
                        for k in 0..<3 { abc[k] = UInt32(strtoul(at!, &at, 10)) - 1 }
                        mesh.triangles.append(abc)
                    }
                    p = UnsafePointer(at!)
                }
                // on to the next line
                while p < end && p.pointee != CChar(UInt8(ascii: "\n")) { p += 1 }
                p += 1
            }
        }
        return mesh
    }
}

/// Writes a file a megabyte at a time instead of building the whole thing in
/// memory first (a big mesh's files were 1.5GB). Goes to a temp file and only
/// replaces the real one at the end, so a cancel or crash never leaves half a
/// file. rename() is the C call that swaps a file into place in one step.
nonisolated final class ChunkWriter {
    private let url: URL, temp: URL
    private let handle: FileHandle
    private var buffer = Data()

    init(_ url: URL) throws {
        self.url = url
        temp = url.appendingPathExtension("partial")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        handle = try FileHandle(forWritingTo: temp)
        buffer.reserveCapacity(1 << 20)
    }

    func write(_ data: Data) throws {
        buffer.append(data)
        if buffer.count >= 1 << 20 {
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    func finish() throws {
        try handle.write(contentsOf: buffer)
        try handle.close()
        guard rename(temp.path, url.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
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
        var poses = frames.poses
        var keep = [Bool](repeating: true, count: frames.count)
        if useICP {
            (poses, keep) = ICP.lineUp(frames) { progress("Lining up frames", $0) }
        }
        // leaving the viewer cancels the job. throws instead of handing back
        // half a mesh, so nothing half done gets saved
        try Task.checkCancellation()
        var volume: TSDFVolume! = TSDFVolume()
        for i in frames.indices where keep[i] {
            try Task.checkCancellation()
            volume.integrate(frames[i], pose: poses[i])
            progress("Fusing frames", Double(i + 1) / Double(frames.count))
        }
        try Task.checkCancellation()
        progress("Making triangles", 1)
        let mesh = volume.extractMesh()
        // done with the TSDF, let it go before the cleanup makes its copies
        // (it's GBs on a big scan)
        volume = nil
        return mesh.droppingSmallPieces()
    }
}
