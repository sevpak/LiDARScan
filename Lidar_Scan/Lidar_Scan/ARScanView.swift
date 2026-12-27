//
//  ARScanView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 9/8/26.
//

import SwiftUI
import ARKit
import MetalKit
import simd

/// Bridges a Metal view into SwiftUI. Runs a world-tracking session with
/// LIDAR scene depth turned on, and draws the camera feed ourselves with
/// `Renderer` instead of letting `ARView` do it.
struct ARScanView: UIViewRepresentable {
    // made by ContentView and passed in, so its buttons can call into it
    let coordinator: Coordinator

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())

        let config = ARWorldTrackingConfiguration()

        // used to turn on sceneReconstruction = .mesh here too, but nothing
        // reads the mesh anymore so it was just extra work for the phone.
        // depth is all we need, and it's only there if we ask for it
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
            // averaged over a few frames, only used for hiding dots behind
            // things. Apple says the raw depth flickers if you show it
            // directly. the recorder still saves the raw one
            config.frameSemantics.insert(.smoothedSceneDepth)
        }

        let coordinator = context.coordinator
        let session = coordinator.session
        session.delegate = coordinator

        // MTKView only keeps a weak reference to its delegate, so the
        // coordinator holds the renderer or it would get freed right away
        coordinator.renderer = Renderer(view: view, mode: .ar(session))
        view.delegate = coordinator.renderer
        coordinator.view = view

        session.run(config)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        // State-driven updates go here later (start/stop, visualization mode).
    }

    func makeCoordinator() -> Coordinator {
        coordinator
    }

    // runs every pixel of the depth map through the same pipeline the
    // center pixel used to go through, and keeps the world space points
    /// Numbers for the info panel on the scanning screen.
    struct ScanStats {
        var points = 0
        var frames = 0
        var distance: Float?  // meters to whatever's in the middle of the screen
        var fps: Double?      // frames ARKit handed us in the last second, should be ~60
        var thermal = ProcessInfo.ThermalState.nominal  // how hot the phone is
    }

    class Coordinator: NSObject, ARSessionDelegate {
        // ARView used to own the session, now nothing does unless we do
        let session = ARSession()
        var renderer: Renderer?

        // need the view's size and orientation to work out where each depth
        // pixel lands on screen. weak since the view already owns us
        weak var view: MTKView?

        // only keep points that land inside a circle this big (in screen
        // points) in the middle of the screen, so you brush it over the
        // object instead of grabbing everything in view. ContentView draws
        // the circle and sets this from its slider
        var brushRadius: CGFloat = 100
        // only add points while this is on. starts off so we don't grab
        // junk from wherever the phone is pointing when the app opens
        var isRecording = false

        // ContentView sets this to show a hint on screen when tracking isn't
        // good enough to scan. gets nil when it's back to normal
        var onTrackingHint: ((String?) -> Void)?

        // ContentView sets this to fill in the info panel. SwiftUI can't see
        // inside the coordinator, so it gets pushed a few times a second
        var onStats: ((ScanStats) -> Void)?
        private var lastStats = Date.distantPast

        // saves keyframes to disk so the scan can be rebuilt after.
        // ContentView tells it where to save when the save button fires
        let recorder = FrameRecorder()

        private var frameCount = 0

        // how many frames ARKit actually hands us each second, to check if
        // something is slowing it down (should be ~60). goes in the info panel
        private var lastFPS: Double?
        private var statsStart = Date()
        private var statsFrames = 0
        // every second's rate while recording, for the .info file on save
        private(set) var recordingFPS: [Double] = []
        // worst the phone got while recording. a hot phone slows itself down,
        // which hurts tracking
        private(set) var worstThermal = ProcessInfo.ThermalState.nominal

        // every point kept so far, in world space. ContentView reads this
        // when the save button fires
        private(set) var points: [simd_float3] = []
        // which way the surface faces at each point, same order as points.
        // zero if it couldn't be worked out. only used for drawing, scans
        // still save just the points
        private(set) var normals: [simd_float3] = []

        // splits the world into little cubes and remembers which ones
        // already have a point, so holding the phone still or rescanning
        // the same spot doesn't keep piling duplicates into points
        private var filledVoxels = Set<simd_int3>()
        private let voxelSize: Float = 0.005 // 5mm

        // only look at every 4th pixel each way, so ~3k pixels per frame
        // instead of all ~49k. turn this down later for a denser cloud
        private let pixelStride = 4

        // only care about stuff close in front of the camera, not the
        // whole room behind whatever object we're scanning
        private let minDistance: Float = 0.15
        private let maxDistance: Float = 0.8

        // depth of the middle pixel of the depth map, in meters. the middle
        // of the depth image lands in the middle of the screen (the screen
        // just crops the edges evenly), so this is how far away the centre
        // of the brush circle is
        private func centerDepth(_ frame: ARFrame) -> Float? {
            guard let depthMap = frame.sceneDepth?.depthMap else { return nil }
            CVPixelBufferLockBaseAddress(depthMap, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
            let row = base + CVPixelBufferGetHeight(depthMap) / 2 * CVPixelBufferGetBytesPerRow(depthMap)
            let depth = row.assumingMemoryBound(to: Float32.self)[CVPixelBufferGetWidth(depthMap) / 2]
            return depth > 0 ? depth : nil
        }

        // wipe the scan so far and start fresh without restarting the app.
        // clearing filledVoxels matters too, otherwise every cube we already
        // saw would still count as filled and nothing new would get added
        func reset() {
            points.removeAll()
            normals.removeAll()
            filledVoxels.removeAll()
            recordingFPS.removeAll()
            worstThermal = .nominal
            renderer?.points = points
            renderer?.normals = normals
            recorder.reset()
        }

        // ARKit calls this only when tracking changes, not every frame, so
        // it's a cheap place to update the hint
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

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            countFrame()
            // info panel, 4 times a second is plenty for numbers. runs while
            // stopped too so the distance shows before you hit record
            if let onStats, Date().timeIntervalSince(lastStats) > 0.25 {
                lastStats = Date()
                onStats(ScanStats(points: points.count, frames: recorder.keptCount,
                                  distance: centerDepth(frame), fps: lastFPS,
                                  thermal: ProcessInfo.processInfo.thermalState))
            }

            // stopped just means skip adding points. the session keeps
            // running so tracking stays locked and the dots stay put
            guard isRecording else { return }

            // if ARKit isn't sure where the phone is, every point from this
            // frame would land in the wrong spot and stay there, so skip it
            guard case .normal = frame.camera.trackingState else { return }

            // checks every frame, but only keeps one when the phone moved
            // enough since the last one
            recorder.add(frame)

            frameCount += 1
            // only bother every 3rd frame, don't need every single one
            guard frameCount % 3 == 0,
                  let sceneDepth = frame.sceneDepth,
                  let confidenceMap = sceneDepth.confidenceMap else { return }

            let depthMap = sceneDepth.depthMap

            CVPixelBufferLockBaseAddress(depthMap, .readOnly)
            CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
            defer {
                CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
                CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly)
            }

            let width = CVPixelBufferGetWidth(depthMap)
            let height = CVPixelBufferGetHeight(depthMap)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
            guard let baseAddress = CVPixelBufferGetBaseAddress(depthMap) else { return }

            // confidence map is one byte per pixel, same width/height as depth
            let confidenceBytesPerRow = CVPixelBufferGetBytesPerRow(confidenceMap)
            guard let confidenceBase = CVPixelBufferGetBaseAddress(confidenceMap) else { return }

            // same for every pixel in this frame, so only work these out once
            let inverseIntrinsics = frame.depthIntrinsics(width: width, height: height).inverse
            let cameraTransform = frame.camera.transform

            // same transform the renderer uses for the camera feed, takes
            // 0-1 image coords to 0-1 screen coords, handling the rotation
            // and the cropped edges. if the view's gone there's no screen
            // to brush on, so skip
            guard let view else { return }
            let viewSize = view.bounds.size
            let orientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait
            let imageToView = frame.displayTransform(for: orientation, viewportSize: viewSize)
            let screenCenter = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)

            var added = 0
            for y in stride(from: 0, to: height, by: pixelStride) {
                let depthRow = baseAddress.advanced(by: y * bytesPerRow)
                    .assumingMemoryBound(to: Float32.self)
                let confidenceRow = confidenceBase.advanced(by: y * confidenceBytesPerRow)
                    .assumingMemoryBound(to: UInt8.self)

                for x in stride(from: 0, to: width, by: pixelStride) {
                    // where this pixel shows up on screen, in points. skip
                    // it if it's outside the brush circle
                    let imagePoint = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width),
                                             y: (CGFloat(y) + 0.5) / CGFloat(height))
                    let viewPoint = imagePoint.applying(imageToView)
                    let dx = viewPoint.x * viewSize.width - screenCenter.x
                    let dy = viewPoint.y * viewSize.height - screenCenter.y
                    guard dx * dx + dy * dy <= brushRadius * brushRadius else { continue }

                    // only keep high. low is basically noise, and medium is
                    // mostly object edges where the sensor blends the object
                    // with whatever's behind it, which makes floating dots
                    let confidence = ARConfidenceLevel(rawValue: Int(confidenceRow[x])) ?? .low
                    guard confidence == .high else { continue }

                    let depth = depthRow[x]
                    guard depth >= minDistance && depth <= maxDistance else { continue }

                    // pixel + depth -> point relative to the camera, using
                    // the lens math. this comes out with y pointing down and
                    // z pointing forward (image convention), but ARKit's
                    // camera space has y up and z pointing back toward you,
                    // so flip y and z or every point lands behind the camera.
                    // +0.5 is the middle of the pixel instead of its top left
                    // corner, same spot the brush check above uses
                    func cameraPoint(_ px: Int, _ py: Int, _ d: Float) -> simd_float3 {
                        var p = inverseIntrinsics * simd_float3(Float(px) + 0.5, Float(py) + 0.5, 1) * d
                        p.y = -p.y
                        p.z = -p.z
                        return p
                    }
                    let cameraSpacePoint = cameraPoint(x, y, depth)

                    // which way the surface faces here: the points 2 pixels
                    // left/right and up/down both lie on the surface, so
                    // crossing the two directions between them points
                    // straight out of it. skipped (zero) at the image edge
                    // or across a depth jump, where the neighbors are on
                    // something else
                    var normal = simd_float3.zero
                    if x >= 2, y >= 2, x + 2 < width, y + 2 < height {
                        func depthAt(_ px: Int, _ py: Int) -> Float {
                            baseAddress.advanced(by: py * bytesPerRow).assumingMemoryBound(to: Float32.self)[px]
                        }
                        let l = depthAt(x - 2, y), r = depthAt(x + 2, y)
                        let u = depthAt(x, y - 2), dn = depthAt(x, y + 2)
                        if max(abs(l - depth), abs(r - depth), abs(u - depth), abs(dn - depth)) < 0.03 {
                            let across = cameraPoint(x + 2, y, r) - cameraPoint(x - 2, y, l)
                            let down = cameraPoint(x, y + 2, dn) - cameraPoint(x, y - 2, u)
                            var n = simd_normalize(simd_cross(across, down))
                            // the camera's at 0 here, so make it point back toward it
                            if simd_dot(n, -cameraSpacePoint) < 0 { n = -n }
                            if !n.x.isNaN { normal = n }
                        }
                    }

                    // move it into world space so it lands in the same
                    // coordinate system no matter where the phone is
                    let worldSpacePoint4 = cameraTransform * simd_float4(cameraSpacePoint, 1)
                    let worldSpacePoint = simd_float3(worldSpacePoint4.x, worldSpacePoint4.y, worldSpacePoint4.z)

                    // which cube this point falls in. insert returns false
                    // if that cube already had a point, so skip it
                    let voxel = simd_int3(floor(worldSpacePoint / voxelSize))
                    guard filledVoxels.insert(voxel).inserted else { continue }

                    points.append(worldSpacePoint)
                    // turn it the same way the camera is turned (no slide
                    // for a direction, so w = 0)
                    normals.append(simd_make_float3(cameraTransform * simd_float4(normal, 0)))
                    added += 1
                }
            }

            print("added \(added) points, total: \(points.count)")

            // give the renderer the updated list so the new dots show up
            renderer?.points = points
            renderer?.normals = normals
        }
    }
}

extension ARScanView.Coordinator {
    // called for every frame ARKit gives us. once a second works out the
    // rate, and while recording keeps it and the phone's temperature for
    // the .info file
    fileprivate func countFrame() {
        statsFrames += 1
        let elapsed = Date().timeIntervalSince(statsStart)
        guard elapsed >= 1 else { return }
        let fps = Double(statsFrames) / elapsed
        statsFrames = 0
        statsStart = Date()
        let thermal = ProcessInfo.processInfo.thermalState
        if isRecording {
            recordingFPS.append(fps)
            if thermal.rawValue > worstThermal.rawValue { worstThermal = thermal }
        }
        lastFPS = fps
    }
}

extension ProcessInfo.ThermalState {
    // nominal and fair are fine, serious and critical mean it's slowing down
    var name: String {
        switch self {
        case .nominal: "cool"
        case .fair: "warm"
        case .serious: "hot"
        case .critical: "very hot"
        @unknown default: "unknown"
        }
    }
}

extension ARFrame {
    // intrinsics are calibrated for the full color camera image, not the
    // smaller depth map, so scale them down to match or the math is wrong.
    // found this out from a bug, center pixel was giving a big x/y offset
    // instead of landing near zero like it should. the live scan and the
    // frame recorder both use this so they always agree
    func depthIntrinsics(width: Int, height: Int) -> simd_float3x3 {
        let scaleX = Float(width) / Float(camera.imageResolution.width)
        let scaleY = Float(height) / Float(camera.imageResolution.height)

        var intrinsics = camera.intrinsics
        intrinsics.columns.0.x *= scaleX // focal length x
        intrinsics.columns.1.y *= scaleY // focal length y
        intrinsics.columns.2.x *= scaleX // optical center x
        intrinsics.columns.2.y *= scaleY // optical center y
        return intrinsics
    }
}
