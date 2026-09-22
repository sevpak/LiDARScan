//
//  ARScanView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 9/8/26.
//

import SwiftUI
import ARKit
import RealityKit
import simd

/// Bridges a UIKit `ARView` into SwiftUI. Runs a world-tracking session with
/// LIDAR scene reconstruction and draws the reconstructed mesh as an overlay.
struct ARScanView: UIViewRepresentable {
    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)

        let config = ARWorldTrackingConfiguration()

        // Only enable the LIDAR mesh on devices that actually have the sensor.
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        config.environmentTexturing = .automatic

        // sceneReconstruction alone doesn't hand us frame.sceneDepth, need
        // to turn that on separately or it's just nil the whole time
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }

        // Point-cloud overlay instead of mesh wireframe—dots filling the
        // scanned surface read better as capture feedback than a wireframe.
        arView.debugOptions.insert(.showFeaturePoints)

        arView.session.delegate = context.coordinator
        arView.session.run(config)
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {
        // State-driven updates go here later (start/stop, visualization mode).
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    // step 1 of the point cloud work: just prove we can actually read
    // real depth numbers off the phone before doing anything fancy with them
    class Coordinator: NSObject, ARSessionDelegate {
        private var frameCount = 0

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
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

            // just grabbing whatever depth value is dead center of the frame
            let centerRow = baseAddress.advanced(by: (height / 2) * bytesPerRow)
            let centerDepth = centerRow.assumingMemoryBound(to: Float32.self)[width / 2]

            // confidence map is one byte per pixel, same width/height as depth
            let confidenceBytesPerRow = CVPixelBufferGetBytesPerRow(confidenceMap)
            guard let confidenceBase = CVPixelBufferGetBaseAddress(confidenceMap) else { return }
            let confidenceRow = confidenceBase.advanced(by: (height / 2) * confidenceBytesPerRow)
            let centerConfidenceRaw = confidenceRow.assumingMemoryBound(to: UInt8.self)[width / 2]
            let centerConfidence = ARConfidenceLevel(rawValue: Int(centerConfidenceRaw)) ?? .low

            // low confidence basically just means noise, skip it
            guard centerConfidence != .low else {
                print("center point dropped, low confidence")
                return
            }

            // only care about stuff close in front of the camera, not the
            // whole room behind whatever object we're scanning
            let minDistance: Float = 0.15
            let maxDistance: Float = 0.8
            guard centerDepth >= minDistance && centerDepth <= maxDistance else {
                print("center point dropped, out of range: \(centerDepth)m")
                return
            }

            // step 4a: turn the pixel + depth into a point relative to the
            // camera, using the lens math (intrinsics). not in world space
            // yet, that's the next step

            // intrinsics are calibrated for the full color camera image, not
            // the smaller depth map, so scale them down to match or the math
            // is wrong. found this out from a bug, center pixel was giving a
            // big x/y offset instead of landing near zero like it should
            let imageResolution = frame.camera.imageResolution
            let scaleX = Float(width) / Float(imageResolution.width)
            let scaleY = Float(height) / Float(imageResolution.height)

            var intrinsics = frame.camera.intrinsics
            intrinsics.columns.0.x *= scaleX // focal length x
            intrinsics.columns.1.y *= scaleY // focal length y
            intrinsics.columns.2.x *= scaleX // optical center x
            intrinsics.columns.2.y *= scaleY // optical center y

            let pixel = simd_float3(Float(width / 2), Float(height / 2), 1)
            let cameraSpacePoint = intrinsics.inverse * pixel * centerDepth

            // step 4b: move the point out of camera space and into world
            // space, so it lands in the same coordinate system no matter
            // where the phone is when it sees this point
            let cameraSpacePoint4 = simd_float4(cameraSpacePoint, 1)
            let worldSpacePoint4 = frame.camera.transform * cameraSpacePoint4
            let worldSpacePoint = simd_float3(worldSpacePoint4.x, worldSpacePoint4.y, worldSpacePoint4.z)

            print("center depth: \(centerDepth)m, confidence: \(centerConfidence.rawValue), world point: \(worldSpacePoint)")
        }
    }
}
