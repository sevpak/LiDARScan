//
//  FrameRecorder.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 11/5/26.
//

import ARKit
import CoreImage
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
///
/// The color image for each keyframe goes in a second file (.color) so the
/// .frames layout stays the same. Same order, one entry per keyframe:
///   length          UInt32, how many bytes of JPEG follow
///   jpeg            the camera image at half size (960x720), JPEG
final class FrameRecorder {
    // only keep a frame once the phone moved or turned this much since the
    // last one kept, so holding still doesn't pile up copies. guesses
    private let minMove: Float = 0.02           // 2cm
    private let minTurn: Float = 3 * .pi / 180  // 3 degrees

    private var lastPose: simd_float4x4?

    // how many frames got kept this scan, for the info panel
    private(set) var keptCount = 0

    // the "Record color" switch on the settings page. only read at the start
    // of a recording (see add) so flipping it mid scan can't leave .color
    // missing frames
    private var colorThisScan = true

    // writing happens on here so the screen doesn't stutter. one at a time
    // in order, so chunks land in the file in the order they came in
    private let queue = DispatchQueue(label: "FrameRecorder")
    private let tempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("current.frames")
    private let colorTempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("current.color")
    // only touched on queue
    private var handle: FileHandle?
    private var colorHandle: FileHandle?

    // turns the camera image into a JPEG. making one is slow, so keep it
    private let imageContext = CIContext()

    init() {
        // if the app died mid scan last time, don't add onto that scan's frames
        try? FileManager.default.removeItem(at: tempURL)
        try? FileManager.default.removeItem(at: colorTempURL)
    }

    // called every frame while recording. most frames get skipped
    func add(_ frame: ARFrame) {
        let pose = frame.camera.transform
        if let lastPose, !movedEnough(from: lastPose, to: pose) { return }
        let start = Date()
        // first keyframe since a reset, lock in the color setting for this scan
        if lastPose == nil {
            // same key the settings page's @AppStorage uses, on by default
            colorThisScan = UserDefaults.standard.object(forKey: "recordColor") as? Bool ?? true
        }
        let withColor = colorThisScan
        guard let sceneDepth = frame.sceneDepth,
              let confidenceMap = sceneDepth.confidenceMap else { return }
        // just a straight copy of the camera image here, the slow shrinking
        // and JPEG happen on the queue. doing the JPEG right here held up
        // ARKit's frames, might be what made tracking drift more on 12/1
        let image = withColor ? copy(frame.capturedImage) : nil
        if withColor && image == nil { return }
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

        print(String(format: "keyframe took %.1fms", Date().timeIntervalSince(start) * 1000))

        queue.async {
            // if the JPEG fails, skip the whole keyframe so .frames and
            // .color always have the same number of entries
            var jpeg: Data?
            if let image {
                jpeg = self.colorJPEG(image)
                if jpeg == nil { return }
            }
            do {
                if self.handle == nil {
                    FileManager.default.createFile(atPath: self.tempURL.path, contents: nil)
                    self.handle = try FileHandle(forWritingTo: self.tempURL)
                }
                try self.handle?.write(contentsOf: chunk)

                if let jpeg {
                    if self.colorHandle == nil {
                        FileManager.default.createFile(atPath: self.colorTempURL.path, contents: nil)
                        self.colorHandle = try FileHandle(forWritingTo: self.colorTempURL)
                    }
                    var length = UInt32(jpeg.count)
                    try self.colorHandle?.write(contentsOf: Data(bytes: &length, count: 4) + jpeg)
                }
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
        let colorDest = scanURL.deletingPathExtension().appendingPathExtension("color")
        queue.async {
            guard self.handle != nil else { return } // nothing recorded yet
            do {
                try FileManager.default.copyItem(at: self.tempURL, to: dest)
                if self.colorHandle != nil {  // color was off for this scan
                    try FileManager.default.copyItem(at: self.colorTempURL, to: colorDest)
                }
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
            try? self.colorHandle?.close()
            self.colorHandle = nil
            try? FileManager.default.removeItem(at: self.colorTempURL)
        }
    }

    // the camera image at half size as a JPEG. CIImage reads the camera's
    // YCbCr format and turns it into normal RGB itself. 0.8 quality is a
    // guess, about 100KB a frame instead of ~3MB raw
    private func colorJPEG(_ image: CVPixelBuffer) -> Data? {
        let half = CIImage(cvPixelBuffer: image).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return imageContext.jpegRepresentation(of: half, colorSpace: sRGB, options: [quality: 0.8])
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

    // our own copy of a camera image, so ARKit gets its buffer back right
    // away. the camera image has 2 planes (brightness, then color at half
    // size), copied row by row since rows can have padding at the end
    private func copy(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        var dest: CVPixelBuffer?
        CVPixelBufferCreate(nil, CVPixelBufferGetWidth(source), CVPixelBufferGetHeight(source),
                            CVPixelBufferGetPixelFormatType(source), nil, &dest)
        guard let dest else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(dest, [])
        defer {
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
            CVPixelBufferUnlockBaseAddress(dest, [])
        }
        for plane in 0..<CVPixelBufferGetPlaneCount(source) {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                  let to = CVPixelBufferGetBaseAddressOfPlane(dest, plane) else { return nil }
            let fromRow = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            let toRow = CVPixelBufferGetBytesPerRowOfPlane(dest, plane)
            let rowBytes = min(fromRow, toRow)
            for y in 0..<CVPixelBufferGetHeightOfPlane(source, plane) {
                memcpy(to + y * toRow, from + y * fromRow, rowBytes)
            }
        }
        return dest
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
