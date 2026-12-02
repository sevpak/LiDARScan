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
/// Touch gestures move an `OrbitCamera` instead. Info panel on top, and a
/// panel at the bottom with the Points / Mesh switch and the buttons.
struct ScanViewerView: View {
    let url: URL

    // made out here so the reset button can reach the camera, same trick
    // ContentView uses for ARScanView's coordinator
    @State private var coordinator = ScanViewerMTK.Coordinator()

    // meshing. the mesh files sit next to the scan, same name
    @State private var meshTask: Task<Void, Never>?
    @State private var step = ""
    @State private var fraction = 0.0
    @State private var failed = false
    // the mesh once it's loaded or made, nil if there isn't one
    @State private var mesh: Mesh?
    @State private var showingMesh = false
    // set on the settings page now, see AccountView
    @AppStorage("useICP") private var useICP = false

    // name, and the rename box
    @State private var title: String?
    @State private var renaming = false
    @State private var renameText = ""

    // uploading to the scan server. remote is the server's copy of this
    // scan, nil if it isn't there (or we couldn't ask)
    @State private var remote: RemoteScan?
    @State private var uploading = false
    @State private var showSignIn = false
    @State private var uploadMessage: String?

    private func sibling(_ ext: String) -> URL { ScanStore.sibling(url, ext) }
    private var hasFrames: Bool { FileManager.default.fileExists(atPath: sibling("frames").path) }
    private var hasMesh: Bool { mesh != nil }

    var body: some View {
        ScanViewerMTK(url: url, coordinator: coordinator)
            .ignoresSafeArea()
            .background(Color.gray)
            // the info panel has the name, so no title up in the bar
            .navigationTitle("")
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
            .overlay(alignment: .top) { infoPanel.padding(.horizontal) }
            .overlay(alignment: .bottom) {
                Group {
                    if meshTask != nil { progressPanel } else { bottomPanel }
                }
                .padding(.horizontal)
            }
            .onAppear(perform: load)
            // backing out of the viewer stops the job, see MeshBuilder
            .onDisappear { meshTask?.cancel() }
            .alert("Rename scan", isPresented: $renaming) {
                TextField("Name", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Rename") {
                    try? ScanStore.setTitle(renameText, for: url)
                    title = ScanStore.title(of: url)
                }
            }
            // carries on with the upload once you're signed in
            .sheet(isPresented: $showSignIn) { SignInView { upload() } }
            .alert(uploadMessage ?? "", isPresented: Binding(
                get: { uploadMessage != nil },
                set: { if !$0 { uploadMessage = nil } }
            )) {}
    }

    // ---- top ----

    private var infoPanel: some View {
        VStack(alignment: .leading, spacing: 3) {
            // tap the name to rename it
            Button {
                renameText = title ?? ""
                renaming = true
            } label: {
                HStack(spacing: 6) {
                    Text(title ?? ScanStore.defaultTitle)
                        .font(.headline)
                        .foregroundStyle(title == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            Text(ScanStore.displayDate(for: url))
            Text("\(ScanStore.pointCount(of: url).formatted()) points · " +
                 (mesh.map { "\($0.triangles.count.formatted()) triangles" } ?? "No mesh yet"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .glassEffect(in: .rect(cornerRadius: 18))
    }

    // ---- bottom ----

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            Picker("Show", selection: $showingMesh) {
                Text("Points").tag(false)
                Text("Mesh").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(!hasMesh)
            .frame(maxWidth: 220)
            .onChange(of: showingMesh) { showSaved() }

            HStack {
                // older scans and pulled ones have no frames, so no meshing
                if hasFrames {
                    panelButton(failed ? "Try again" : (hasMesh ? "Remesh" : "Make mesh"),
                                hasMesh ? "arrow.triangle.2.circlepath" : "cube.transparent") { makeMesh() }
                }
                uploadButton
                // share sheet for the mesh files: AirDrop to the Mac, save to
                // Files, etc. both at once, OBJ for Blender, STL for SolidWorks
                ShareLink(items: [sibling("obj"), sibling("stl")]) {
                    panelLabel("Export", "square.and.arrow.up")
                }
                .disabled(!hasMesh)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .glassEffect(in: .rect(cornerRadius: 26))
    }

    // step name + bar while it works, and a way out
    private var progressPanel: some View {
        VStack(spacing: 10) {
            HStack {
                Text(step)
                Spacer()
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            ProgressView(value: fraction).tint(.cyan)
            Button("Cancel") { meshTask?.cancel() }
                .font(.footnote)
        }
        .padding(16)
        .glassEffect(in: .rect(cornerRadius: 26))
    }

    // Upload / Uploaded / Upload mesh, from what the server says
    @ViewBuilder private var uploadButton: some View {
        if uploading {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            let objDate = try? sibling("obj").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            switch UploadStatus.of(objModified: hasMesh ? objDate : nil, remote: remote, title: title) {
            case .upToDate:
                panelLabel("Uploaded", "checkmark.icloud", tint: .green)
            case .meshNewer:
                panelButton("Upload mesh", "icloud.and.arrow.up") { tappedUpload() }
            case .renamed:
                panelButton("Update", "icloud.and.arrow.up") { tappedUpload() }
            case .notUploaded:
                panelButton("Upload", "icloud.and.arrow.up") { tappedUpload() }
            }
        }
    }

    private func panelButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { panelLabel(title, icon) }
    }

    // icon with the word under it, same as the scanning screen's dock
    private func panelLabel(_ title: String, _ icon: String, tint: Color = .white) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3).foregroundStyle(tint)
            Text(title).font(.caption2)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
    }

    // ---- actions ----

    private func load() {
        title = ScanStore.title(of: url)
        // reading a big OBJ can take a sec, so off the main thread
        let obj = sibling("obj")
        Task {
            mesh = await Task.detached { try? MeshFile.readOBJ(obj) }.value
            await refreshStatus()
        }
    }

    private func refreshStatus() async {
        remote = await ScanServer.remoteScans()?[url.deletingPathExtension().lastPathComponent]
    }

    private func tappedUpload() {
        if ScanServer.isSignedIn { upload() } else { showSignIn = true }
    }

    private func upload() {
        uploading = true
        Task {
            do {
                try await ScanServer.upload(scan: url)
                await refreshStatus()
            } catch {
                uploadMessage = "Upload failed. \(error.localizedDescription)"
            }
            uploading = false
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
                let made = try MeshBuilder.build(from: frames, useICP: useICP) { name, f in
                    // progress comes in from the background, the screen
                    // can only be updated from the main thread
                    Task { @MainActor in
                        step = name
                        fraction = f
                    }
                }
                try MeshFile.writeOBJ(made, to: obj)
                try MeshFile.writeSTL(made, to: stl)
                await MainActor.run {
                    meshTask = nil
                    mesh = made
                    showingMesh = true
                    coordinator.show(made)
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
        if showingMesh, let mesh {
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
