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

        // Point-cloud overlay instead of mesh wireframe — dots filling the
        // scanned surface read better as capture feedback than a wireframe.
        arView.debugOptions.insert(.showFeaturePoints)

        arView.session.run(config)
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {
        // State-driven updates go here later (start/stop, visualization mode).
    }
}
