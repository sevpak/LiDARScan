//
//  ScanViewerView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/28/26.
//

import SwiftUI
import MetalKit
import simd

/// Shows one saved scan in a grey void. No ARKit session and no camera
/// feed, since an old scan can't be lined back up with the real world.
/// Touch gestures move an `OrbitCamera` instead.
struct ScanViewerView: View {
    let url: URL

    // made out here so the reset button can reach the camera, same trick
    // ContentView uses for ARScanView's coordinator
    @State private var coordinator = ScanViewerMTK.Coordinator()

    var body: some View {
        ScanViewerMTK(url: url, coordinator: coordinator)
            .ignoresSafeArea()
            .background(Color.gray)
            .navigationTitle(ScanStore.displayDate(for: url))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        coordinator.resetView()
                    } label: {
                        Label("Reset view", systemImage: "scope")
                    }
                }
            }
    }
}

private struct ScanViewerMTK: UIViewRepresentable {
    let url: URL
    let coordinator: Coordinator

    func makeCoordinator() -> Coordinator { coordinator }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.preferredFramesPerSecond = 60

        let camera = OrbitCamera()
        let renderer = Renderer(view: view, mode: .viewer(camera))

        if let points = try? ScanStore.load(url) {
            camera.frame(points: points)
            renderer.points = points
        }

        context.coordinator.camera = camera
        context.coordinator.renderer = renderer
        view.delegate = renderer

        // one-finger pan rotates (orbit), two-finger pan translates the
        // target, pinch zooms. attached to the Metal view directly
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)

        let twoPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTwoFingerPan(_:)))
        twoPan.minimumNumberOfTouches = 2
        twoPan.maximumNumberOfTouches = 2
        view.addGestureRecognizer(twoPan)

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(pinch)

        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Coordinator: NSObject {
        var camera: OrbitCamera?
        var renderer: Renderer?

        // back to how the scan looked when it opened
        func resetView() {
            guard let camera, let renderer else { return }
            camera.frame(points: renderer.points)
        }

        @objc func handlePan(_ g: UIPanGestureRecognizer) {
            guard let camera, let view = g.view else { return }
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            // scale drag distance to radians, tune by eye. signs are set up
            // like Blender: the side of the scan facing you moves with your
            // finger, like you're spinning the object. under the hood the
            // camera circles the other way, which looks exactly the same
            let dx = Float(-t.x) * 0.01
            let dy = Float(t.y) * 0.01
            camera.orbit(dx: dx, dy: dy)
        }

        @objc func handleTwoFingerPan(_ g: UIPanGestureRecognizer) {
            guard let camera, let view = g.view else { return }
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            // scale the pan by distance so it feels the same whether you're
            // zoomed in close or pulled way back
            let k = camera.distance * 0.002
            camera.pan(dx: Float(-t.x) * k, dy: Float(t.y) * k)
        }

        @objc func handlePinch(_ g: UIPinchGestureRecognizer) {
            guard let camera else { return }
            camera.zoom(scale: Float(g.scale))
            g.scale = 1
        }
    }
}
