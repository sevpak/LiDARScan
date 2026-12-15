//
//  Frames.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import Foundation
import simd

/// One keyframe read back out of a .frames file. Layout is in FrameRecorder.swift.
nonisolated struct RecordedFrame {
    var pose: simd_float4x4        // camera -> world, from ARKit
    var intrinsics: simd_float3x3  // scaled to the depth map
    var width: Int
    var height: Int
    var depth: [Float]             // meters, row by row
    var confidence: [UInt8]        // 0 low, 1 medium, 2 high
}

// reading .frames files and turning depth pixels into points. same filters
// as tools/rebuild_scan.py, and the live scan except the live scan still
// only keeps high confidence. no ARKit in here on purpose so
// this file also builds on the Mac (tools/mesh_check.sh)
nonisolated enum Frames {
    static let minDistance: Float = 0.15
    static let maxDistance: Float = 0.8
    // keep medium and high (ARConfidenceLevel 1 and 2). was high only since
    // 11/5, but thin parts like the chair's spokes only ever come back
    // medium, so high only erased them. the extra loose bits medium brings
    // get dropped by droppingSmallPieces
    static let minConfidence: UInt8 = 1
    // skip this many pixels around the edge, they made haze past corners
    static let border = 12

    static func load(_ url: URL) throws -> FrameFile {
        try FrameFile(url)
    }

    // the depth reading at pixel (x, y), or nil if it gets thrown out
    static func depth(_ f: RecordedFrame, x: Int, y: Int) -> Float? {
        if x < border || x >= f.width - border || y < border || y >= f.height - border { return nil }
        let i = y * f.width + x
        let d = f.depth[i]
        guard f.confidence[i] >= minConfidence, d >= minDistance, d <= maxDistance else { return nil }
        return d
    }

    // every kept pixel as a 3D point in camera space (ARKit's: y up, z back).
    // stride 4 = every 4th pixel each way, what ICP uses
    static func cameraPoints(_ f: RecordedFrame, stride step: Int = 1) -> [simd_float3] {
        var out: [simd_float3] = []
        for y in stride(from: 0, to: f.height, by: step) {
            for x in stride(from: 0, to: f.width, by: step) {
                guard let d = depth(f, x: x, y: y) else { continue }
                out.append(cameraPoint(f, x, y, d))
            }
        }
        return out
    }

    // one pixel + its depth as a point in camera space. middle of the pixel,
    // same as ARScanView. image has y down and z forward, ARKit's camera has
    // y up and z back, so flip both
    static func cameraPoint(_ f: RecordedFrame, _ x: Int, _ y: Int, _ d: Float) -> simd_float3 {
        let fx = f.intrinsics[0][0], fy = f.intrinsics[1][1]
        let cx = f.intrinsics[2][0], cy = f.intrinsics[2][1]
        return simd_float3((Float(x) + 0.5 - cx) / fx * d, -((Float(y) + 0.5 - cy) / fy * d), -d)
    }

    // points for ICP to line up, picked so every direction the surfaces face
    // gets about the same say ("normal-space sampling", Rusinkiewicz and Levoy,
    // "Efficient Variants of the ICP Algorithm", 2001). without it the floor
    // is most of every frame, so ICP lined up the floor and let the object
    // slip (the chair's back came out doubled). which way each point faces
    // comes from its neighbors 2 pixels over, same as the live dots
    static func balancedPoints(_ f: RecordedFrame, perDirection: Int = 150) -> [simd_float3] {
        var groups: [SIMD3<Int32>: [simd_float3]] = [:]
        for y in stride(from: 2, to: f.height - 2, by: 2) {
            for x in stride(from: 2, to: f.width - 2, by: 2) {
                guard let d = depth(f, x: x, y: y),
                      let l = depth(f, x: x - 2, y: y), let r = depth(f, x: x + 2, y: y),
                      let u = depth(f, x: x, y: y - 2), let dn = depth(f, x: x, y: y + 2),
                      max(abs(l - d), abs(r - d), abs(u - d), abs(dn - d)) < 0.03 else { continue }
                let p = cameraPoint(f, x, y, d)
                let across = cameraPoint(f, x + 2, y, r) - cameraPoint(f, x - 2, y, l)
                let down = cameraPoint(f, x, y + 2, dn) - cameraPoint(f, x, y - 2, u)
                var n = simd_normalize(simd_cross(across, down))
                if n.x.isNaN { continue }
                if simd_dot(n, -p) < 0 { n = -n }  // face the camera
                // rounding n * 2 sorts directions into ~26 rough groups
                groups[SIMD3<Int32>((n * 2).rounded(.toNearestOrAwayFromZero)), default: []].append(p)
            }
        }
        // up to perDirection from each group, spread evenly through it
        return groups.values.flatMap { g -> [simd_float3] in
            g.count <= perDirection ? g : (0..<perDirection).map { g[$0 * g.count / perDirection] }
        }
    }

    static func toWorld(_ T: simd_float4x4, _ points: [simd_float3]) -> [simd_float3] {
        points.map { simd_make_float3(T * simd_float4($0, 1)) }
    }
}

/// The frames in a .frames file, read one at a time only when asked for.
/// Used to copy every frame into memory up front, which was over 2GB for a
/// big scan (a whole truck, 8800 frames) and got the app killed. Works like
/// an array (frames[i], frames.count, for f in frames) so nothing else had
/// to change.
nonisolated struct FrameFile: RandomAccessCollection {
    // mapped means the file isn't read into memory all at once, the system
    // pages it in from storage as it gets used and can drop those pages
    // again when it needs the memory
    private let data: Data
    private let width: Int, height: Int, size: Int
    let startIndex = 0
    let endIndex: Int

    init(_ url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        width = data.count >= 108 ? Int(data.loadLE(UInt32.self, at: 100)) : 0
        height = data.count >= 108 ? Int(data.loadLE(UInt32.self, at: 104)) : 0
        size = 108 + width * height * 5
        // whole chunks only. if the app died mid write the last one is cut
        // short, just leave it off
        endIndex = data.count >= 108 ? data.count / size : 0
    }

    // just the camera poses, without reading any depth
    var poses: [simd_float4x4] { indices.map { pose(at: $0 * size) } }

    subscript(i: Int) -> RecordedFrame {
        let start = i * size
        // saved column by column, same order simd stores them in
        var f = [Float](repeating: 0, count: 9)
        for j in 0..<9 { f[j] = data.loadLE(Float.self, at: start + 64 + j * 4) }
        let intrinsics = simd_float3x3(columns: (
            SIMD3(f[0], f[1], f[2]), SIMD3(f[3], f[4], f[5]), SIMD3(f[6], f[7], f[8])))
        let pixels = width * height
        let depthStart = start + 108
        let confStart = depthStart + pixels * 4
        var depth = [Float](repeating: 0, count: pixels)
        _ = depth.withUnsafeMutableBytes { data.copyBytes(to: $0, from: depthStart..<confStart) }
        let confidence = [UInt8](data[confStart..<confStart + pixels])
        return RecordedFrame(pose: pose(at: start), intrinsics: intrinsics, width: width,
                             height: height, depth: depth, confidence: confidence)
    }

    private func pose(at start: Int) -> simd_float4x4 {
        var f = [Float](repeating: 0, count: 16)
        for j in 0..<16 { f[j] = data.loadLE(Float.self, at: start + j * 4) }
        return simd_float4x4(columns: (
            SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]),
            SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
    }
}

nonisolated private extension Data {
    // read a number at a byte offset. loadUnaligned since the offsets
    // aren't always lined up to the number's size
    func loadLE<T>(_ type: T.Type, at offset: Int) -> T {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }
}
