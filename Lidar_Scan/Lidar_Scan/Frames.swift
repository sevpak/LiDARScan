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

    static func load(_ url: URL) throws -> [RecordedFrame] {
        // mapped means the file isn't read into memory all at once, the
        // system pages it in as we go. recordings can be 300MB+
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count >= 108 else { return [] }
        let width = Int(data.loadLE(UInt32.self, at: 100))
        let height = Int(data.loadLE(UInt32.self, at: 104))
        let pixels = width * height
        let size = 108 + pixels * 5
        // whole chunks only. if the app died mid write the last one is cut
        // short, just leave it off
        let count = data.count / size

        var frames: [RecordedFrame] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            let start = i * size
            // saved column by column, same order simd stores them in
            var f = [Float](repeating: 0, count: 25)
            for j in 0..<25 { f[j] = data.loadLE(Float.self, at: start + j * 4) }
            let pose = simd_float4x4(columns: (
                SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]),
                SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
            let intrinsics = simd_float3x3(columns: (
                SIMD3(f[16], f[17], f[18]), SIMD3(f[19], f[20], f[21]), SIMD3(f[22], f[23], f[24])))

            let depthStart = start + 108
            let confStart = depthStart + pixels * 4
            var depth = [Float](repeating: 0, count: pixels)
            _ = depth.withUnsafeMutableBytes { data.copyBytes(to: $0, from: depthStart..<confStart) }
            let confidence = [UInt8](data[confStart..<confStart + pixels])
            frames.append(RecordedFrame(pose: pose, intrinsics: intrinsics, width: width,
                                        height: height, depth: depth, confidence: confidence))
        }
        return frames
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
        let fx = f.intrinsics[0][0], fy = f.intrinsics[1][1]
        let cx = f.intrinsics[2][0], cy = f.intrinsics[2][1]
        var out: [simd_float3] = []
        for y in stride(from: 0, to: f.height, by: step) {
            for x in stride(from: 0, to: f.width, by: step) {
                guard let d = depth(f, x: x, y: y) else { continue }
                // middle of the pixel, same as ARScanView. image has y down
                // and z forward, ARKit's camera has y up and z back, so flip both
                let px = (Float(x) + 0.5 - cx) / fx * d
                let py = (Float(y) + 0.5 - cy) / fy * d
                out.append(simd_float3(px, -py, -d))
            }
        }
        return out
    }

    static func toWorld(_ T: simd_float4x4, _ points: [simd_float3]) -> [simd_float3] {
        points.map { simd_make_float3(T * simd_float4($0, 1)) }
    }
}

nonisolated private extension Data {
    // read a number at a byte offset. loadUnaligned since the offsets
    // aren't always lined up to the number's size
    func loadLE<T>(_ type: T.Type, at offset: Int) -> T {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }
}
