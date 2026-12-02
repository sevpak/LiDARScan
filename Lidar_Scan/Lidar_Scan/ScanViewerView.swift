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

    // meshing. the mesh files sit next to the scan, same name
    @State private var meshTask: Task<Void, Never>?
    @State private var step = ""
    @State private var fraction = 0.0
    @State private var hasMesh = false
    @State private var showingMesh = false
    @State private var failed = false
    // AppStorage so the switch stays how you left it between scans and
    // app launches. off by default, see MeshBuilder
    @AppStorage("useICP") private var useICP = false

    // uploading to the scan server
    @State private var uploading = false
    @State private var showSignIn = false
    @State private var uploadMessage: String?

    private func sibling(_ ext: String) -> URL { url.deletingPathExtension().appendingPathExtension(ext) }
    private var hasFrames: Bool { FileManager.default.fileExists(atPath: sibling("frames").path) }

    var body: some View {
        ScanViewerMTK(url: url, coordinator: coordinator)
            .ignoresSafeArea()
            .background(Color.gray)
            .navigationTitle(ScanStore.displayDate(for: url))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // share sheet for the mesh files: AirDrop to the Mac, save to
                // Files, etc. both at once, OBJ for Blender, STL for SolidWorks
                if hasMesh && meshTask == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(items: [sibling("obj"), sibling("stl")]) {
                            Label("Export mesh", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                // sends the scan (and mesh if there is one) to the site. hidden
                // while meshing so it can't send half finished mesh files
                if meshTask == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        if uploading {
                            ProgressView()
                        } else {
                            Button {
                                if ScanServer.isSignedIn { upload() } else { showSignIn = true }
                            } label: {
                                Label("Upload", systemImage: "icloud.and.arrow.up")
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        coordinator.resetView()
                    } label: {
                        Label("Reset view", systemImage: "scope")
                    }
                }
            }
            .overlay(alignment: .bottom) {
                Group {
                    if meshTask != nil {
                        // step name + bar while it works
                        VStack {
                            Text(step)
                            ProgressView(value: fraction)
                        }
                        .padding()
                        .glassEffect()
                    } else if hasMesh || hasFrames {
                        VStack {
                            if hasFrames {
                                Toggle("Line up frames (ICP)", isOn: $useICP)
                                    .padding(.horizontal)
                                    .padding(.vertical, 8)
                                    .glassEffect()
                            }
                            meshButtons
                        }
                    }
                }
                .padding(40)
            }
            .onAppear {
                hasMesh = FileManager.default.fileExists(atPath: sibling("obj").path)
            }
            // backing out of the viewer stops the job, see MeshBuilder
            .onDisappear { meshTask?.cancel() }
            // carries on with the upload once you're signed in
            .sheet(isPresented: $showSignIn) { SignInView { upload() } }
            .alert(uploadMessage ?? "", isPresented: Binding(
                get: { uploadMessage != nil },
                set: { if !$0 { uploadMessage = nil } }
            )) {}
    }

    private func upload() {
        uploading = true
        Task {
            do {
                try await ScanServer.upload(scan: url)
                uploadMessage = hasMesh ? "Uploaded scan and mesh" : "Uploaded scan"
            } catch {
                uploadMessage = "Upload failed. \(error.localizedDescription)"
            }
            uploading = false
        }
    }

    // Show mesh + Remesh once there's a mesh, Make mesh before that
    @ViewBuilder private var meshButtons: some View {
        if hasMesh {
            HStack {
                Button(showingMesh ? "Show points" : "Show mesh") {
                    showingMesh.toggle()
                    showSaved()
                }
                .buttonStyle(.glass)
                // run the whole thing again from the frames. the new files
                // replace the old ones once it's done
                if hasFrames {
                    Button("Remesh") { makeMesh() }
                        .buttonStyle(.glass)
                }
            }
        } else {
            // older scans from before the frame recorder can't be meshed,
            // and don't get here since hasFrames is false for them
            Button(failed ? "Mesh failed, try again" : "Make mesh") { makeMesh() }
                .buttonStyle(.glass)
        }
    }

    private func makeMesh() {
        failed = false
        step = "Loading frames"
        fraction = 0
        let frames = sibling("frames"), obj = sibling("obj"), stl = sibling("stl")
        let useICP = useICP
        // detached so it runs on a background thread instead of the main
        // one, otherwise the screen freezes for the whole thing
        meshTask = Task.detached(priority: .userInitiated) {
            do {
                let mesh = try MeshBuilder.build(from: frames, useICP: useICP) { name, f in
                    // progress comes in from the background, the screen
                    // can only be updated from the main thread
                    Task { @MainActor in
                        step = name
                        fraction = f
                    }
                }
                try MeshFile.writeOBJ(mesh, to: obj)
                try MeshFile.writeSTL(mesh, to: stl)
                await MainActor.run {
                    meshTask = nil
                    hasMesh = true
                    showingMesh = true
                    coordinator.show(mesh)
                }
            } catch {
                if !(error is CancellationError) { print("mesh failed: \(error)") }
                await MainActor.run {
                    meshTask = nil
                    failed = !(error is CancellationError)
                }
            }
        }
    }

    // swap the viewer between the scan's points and the mesh
    private func showSaved() {
        if showingMesh, let mesh = try? MeshFile.readOBJ(sibling("obj")) {
            coordinator.show(mesh)
        } else if let points = try? ScanStore.load(url) {
            coordinator.show(points)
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

        func show(_ points: [simd_float3]) {
            guard let camera, let renderer else { return }
            renderer.mesh = nil
            renderer.points = points
            camera.frame(points: points)
        }

        func show(_ mesh: Mesh) {
            guard let camera, let renderer else { return }
            renderer.points = []
            renderer.mesh = mesh
            camera.frame(points: mesh.vertices)
        }

        // back to how the scan looked when it opened
        func resetView() {
            guard let camera, let renderer else { return }
            camera.frame(points: renderer.mesh?.vertices ?? renderer.points)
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
