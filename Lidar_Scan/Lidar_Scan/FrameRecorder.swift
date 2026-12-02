//
//  FrameRecorder.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 11/5/26.
//

import ARKit
import simd

/// Saves the raw depth data for keyframes while scanning, so the points can
/// be placed again after the scan instead of only once, live.
///
/// The file is one fixed size chunk per keyframe, little endian:
///   pose           16 x Float32, frame.camera.transform column by column
///   intrinsics      9 x Float32, scaled to the depth map, column by column
///   width, height   2 x UInt32
///   depth           width * height x Float32, row by row, in meters
///   confidence      width * height x UInt8, row by row (0 low, 1 medium, 2 high)
final class FrameRecorder {
    // only keep a frame once the phone moved or turned this much since the
    // last one kept, so holding still doesn't pile up copies. guesses
    private let minMove: Float = 0.02           // 2cm
    private let minTurn: Float = 3 * .pi / 180  // 3 degrees

    private var lastPose: simd_float4x4?

    // how many frames got kept this scan, for the info panel
    private(set) var keptCount = 0

    // writing happens on here so the screen doesn't stutter. one at a time
    // in order, so chunks land in the file in the order they came in
    private let queue = DispatchQueue(label: "FrameRecorder")
    private let tempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("current.frames")
    // only touched on queue
    private var handle: FileHandle?

    init() {
        // if the app died mid scan last time, don't add onto that scan's frames
        try? FileManager.default.removeItem(at: tempURL)
    }

    // called every frame while recording. most frames get skipped
    func add(_ frame: ARFrame) {
        let pose = frame.camera.transform
        if let lastPose, !movedEnough(from: lastPose, to: pose) { return }
        guard let sceneDepth = frame.sceneDepth,
              let confidenceMap = sceneDepth.confidenceMap else { return }
        lastPose = pose
        keptCount += 1

        // copy everything out now. ARKit reuses its buffers and holding on
        // to frames makes it stall, so the background queue only gets bytes
        let depthMap = sceneDepth.depthMap
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        let intrinsics = frame.depthIntrinsics(width: width, height: height)

        var chunk = Data()
        // floats one by one instead of copying the matrices whole, since a
        // simd_float3x3 is padded out to 48 bytes in memory, not 36
        var floats: [Float] = []
        for c in 0..<4 { floats += [pose[c].x, pose[c].y, pose[c].z, pose[c].w] }
        for c in 0..<3 { floats += [intrinsics[c].x, intrinsics[c].y, intrinsics[c].z] }
        floats.withUnsafeBytes { chunk.append(contentsOf: $0) }
        [UInt32(width), UInt32(height)].withUnsafeBytes { chunk.append(contentsOf: $0) }
        appendRows(of: depthMap, bytesPerPixel: 4, to: &chunk)
        appendRows(of: confidenceMap, bytesPerPixel: 1, to: &chunk)

        queue.async {
            do {
                if self.handle == nil {
                    FileManager.default.createFile(atPath: self.tempURL.path, contents: nil)
                    self.handle = try FileHandle(forWritingTo: self.tempURL)
                }
                try self.handle?.write(contentsOf: chunk)
            } catch {
                print("frame write failed: \(error)")
            }
        }
    }

    // put a copy of the frames next to a saved scan, same name but .frames.
    // copy instead of move so scanning more and saving again still has all
    // of them, same as the points
    func save(nextTo scanURL: URL) {
        let dest = scanURL.deletingPathExtension().appendingPathExtension("frames")
        queue.async {
            guard self.handle != nil else { return } // nothing recorded yet
            do {
                try FileManager.default.copyItem(at: self.tempURL, to: dest)
            } catch {
                print("frames save failed: \(error)")
            }
        }
    }

    func reset() {
        lastPose = nil
        keptCount = 0
        queue.async {
            try? self.handle?.close()
            self.handle = nil
            try? FileManager.default.removeItem(at: self.tempURL)
        }
    }

    private func movedEnough(from a: simd_float4x4, to b: simd_float4x4) -> Bool {
        // the 4th column of a pose is where the phone is
        let moved = simd_distance(simd_make_float3(a.columns.3), simd_make_float3(b.columns.3))
        // the turn that gets from one to the other, as an angle. it can come
        // out as the long way around (more than 180°), so take the short way
        let angle = (simd_quatf(a).inverse * simd_quatf(b)).angle
        let turned = min(angle, 2 * .pi - angle)
        return moved > minMove || turned > minTurn
    }

    // rows in a pixel buffer can have extra padding at the end, so copy just
    // the real pixels one row at a time
    private func appendRows(of buffer: CVPixelBuffer, bytesPerPixel: Int, to data: inout Data) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let rowBytes = CVPixelBufferGetWidth(buffer) * bytesPerPixel
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<CVPixelBufferGetHeight(buffer) {
            data.append(base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self),
                        count: rowBytes)
        }
    }
}
