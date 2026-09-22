//
//  ARScanView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 9/8/26.
//

import SwiftUI
import ARKit
import RealityKit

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
            guard frameCount % 3 == 0, let depthMap = frame.sceneDepth?.depthMap else { return }

            CVPixelBufferLockBaseAddress(depthMap, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

            let width = CVPixelBufferGetWidth(depthMap)
            let height = CVPixelBufferGetHeight(depthMap)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
            guard let baseAddress = CVPixelBufferGetBaseAddress(depthMap) else { return }

            // just grabbing whatever depth value is dead center of the frame
            let centerRow = baseAddress.advanced(by: (height / 2) * bytesPerRow)
            let centerDepth = centerRow.assumingMemoryBound(to: Float32.self)[width / 2]

            print("center depth: \(centerDepth)m") // should go up/down as you move the phone
        }
    }
}
