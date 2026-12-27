//
//  ContentView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 9/8/26.
//

import SwiftUI

/// The scanning screen. Camera with the dots over it, an info panel on top,
/// the brush size on the right edge, and one dock at the bottom for
/// everything you tap.
struct ContentView: View {
    // made out here instead of inside ARScanView so the buttons can reach
    // it. @State keeps the same one around when the view redraws
    @State private var coordinator = ARScanView.Coordinator()

    // SwiftUI can't see changes inside the Coordinator, so keep our own
    // copy for the button icon and push it over whenever it flips
    @State private var isRecording = false

    // same deal for the brush size, the slider changes this and it gets
    // pushed over to the coordinator. starts at the coordinator's default
    @State private var brushRadius: CGFloat = 100

    // when we last saved, so the save button can show a check mark for a
    // second and a half after
    @State private var lastSaveTick: Date? = nil

    // set by the coordinator when tracking goes bad, nil when it's fine
    @State private var trackingHint: String? = nil

    // info panel numbers, pushed over from the coordinator
    @State private var stats = ARScanView.ScanStats()

    // recording time. time from earlier record/stop rounds plus the
    // current one, so stopping and starting again keeps counting up
    @State private var recordedBefore: TimeInterval = 0
    @State private var recordingSince: Date? = nil

    // the "Name this scan" box
    @State private var naming = false
    @State private var newTitle = ""

    var body: some View {
        NavigationStack {
            ARScanView(coordinator: coordinator)
                .ignoresSafeArea()
                .overlay {
                    // the brush, only points inside this circle get scanned.
                    // ignoresSafeArea so it's centered on the same full screen
                    // the camera view fills, and no hit testing so taps go
                    // through to the buttons. cyan while recording
                    Circle()
                        .stroke(isRecording ? .cyan : .white.opacity(0.8), lineWidth: 2)
                        .frame(width: brushRadius * 2, height: brushRadius * 2)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .top) { infoPanel.padding(.horizontal) }
                .overlay(alignment: .trailing) { brushSlider.padding(.trailing, 10) }
                .overlay(alignment: .bottom) { dock.padding(.horizontal) }
                .onAppear {
                    coordinator.onTrackingHint = { trackingHint = $0 }
                    coordinator.onStats = { stats = $0 }
                }
                .alert("Name this scan", isPresented: $naming) {
                    TextField("Name", text: $newTitle)
                    Button("Skip", role: .cancel) { saveScan(title: nil) }
                    Button("Save") { saveScan(title: newTitle) }
                } message: {
                    Text("You can rename it later from the viewer.")
                }
                .toolbar(.hidden, for: .navigationBar)
        }
    }

    // ---- info panel ----

    private var infoPanel: some View {
        VStack(spacing: 8) {
            HStack {
                stat(shortCount(stats.points), "points")
                // TimelineView redraws every second so the clock ticks
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    stat(clock(at: context.date), "recording")
                }
                stat("\(stats.frames)", "frames")
            }
            HStack(spacing: 6) {
                // green when ARKit knows where the phone is, orange with the
                // reason when it doesn't
                Circle()
                    .fill(trackingHint == nil ? .green : .orange)
                    .frame(width: 8, height: 8)
                Text(trackingHint ?? "Tracking good")
                if let distance = stats.distance {
                    Text("· \(Int((distance * 100).rounded())) cm away")
                        .foregroundStyle(.secondary)
                }
                // how many frames ARKit is giving us, should be ~60. orange
                // if it's dropping, plus the phone's temperature if it's
                // warm, since both can make tracking drift
                if let fps = stats.fps {
                    Text("· \(Int(fps.rounded())) fps")
                        .foregroundStyle(fps < 50 ? .orange : .secondary)
                }
                if stats.thermal != .nominal {
                    Text("· \(stats.thermal.name)")
                        .foregroundStyle(stats.thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? .orange : .secondary)
                }
            }
            .font(.footnote)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .glassEffect(in: .rect(cornerRadius: 22))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // 48210 -> "48.2k" so it fits in the column
    private func shortCount(_ n: Int) -> String {
        n < 1000 ? "\(n)" : String(format: "%.1fk", Double(n) / 1000)
    }

    private func clock(at now: Date) -> String {
        let total = Int(recordedBefore + (recordingSince.map { now.timeIntervalSince($0) } ?? 0))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // ---- brush size ----

    // a normal slider turned on its side, + at the top and - at the bottom.
    // in screen points, range is a guess, tune by eye
    private var brushSlider: some View {
        VStack(spacing: 8) {
            Image(systemName: "plus")
            Slider(value: $brushRadius, in: 40...180) {
                Text("Brush size")
            }
            .frame(width: 150)
            .rotationEffect(.degrees(-90))
            .frame(width: 30, height: 150)
            Image(systemName: "minus")
        }
        .font(.caption)
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .glassEffect(in: .capsule)
        .onChange(of: brushRadius) {
            coordinator.brushRadius = brushRadius
        }
    }

    // ---- dock ----

    private var dock: some View {
        HStack {
            NavigationLink {
                ScanLibraryView()
            } label: {
                dockLabel("Library", "square.stack.3d.up")
            }

            // clear and save only make sense while stopped. hidden instead of
            // removed so the record button stays in the middle
            dockButton("Clear", "arrow.counterclockwise") {
                coordinator.reset()
                recordedBefore = 0
            }
            .opacity(isRecording ? 0 : 1)
            .disabled(isRecording)

            Button {
                toggleRecording()
            } label: {
                // white ring with a red dot, turns into a red square while
                // recording, same idea as the camera app
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 64, height: 64)
                    RoundedRectangle(cornerRadius: isRecording ? 6 : 24)
                        .fill(.red)
                        .frame(width: isRecording ? 26 : 48, height: isRecording ? 26 : 48)
                }
                .animation(.easeInOut(duration: 0.15), value: isRecording)
            }
            .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
            .frame(maxWidth: .infinity)

            dockButton("Save", showSavedCheck ? "checkmark" : "square.and.arrow.down") {
                newTitle = ""
                naming = true
            }
            .opacity(isRecording ? 0 : 1)
            .disabled(isRecording)

            // spacer the same width as a button so record stays centred
            dockLabel("", "circle").hidden()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .glassEffect(in: .capsule)
    }

    private func dockButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { dockLabel(title, icon) }
    }

    // icon with the word under it
    private func dockLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption2)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
    }

    // ---- actions ----

    private func toggleRecording() {
        isRecording.toggle()
        coordinator.isRecording = isRecording
        if isRecording {
            recordingSince = Date()
        } else if let since = recordingSince {
            recordedBefore += Date().timeIntervalSince(since)
            recordingSince = nil
        }
    }

    private var showSavedCheck: Bool {
        guard let t = lastSaveTick else { return false }
        return Date().timeIntervalSince(t) < 1.5
    }

    // Skip passes nil, which leaves it untitled
    private func saveScan(title: String?) {
        do {
            let url = try ScanStore.save(coordinator.points)
            coordinator.recorder.save(nextTo: url)
            try? ScanStore.setTitle(title, for: url)
            let fps = coordinator.recordingFPS
            ScanStore.writeInfo([
                "recordColor": UserDefaults.standard.object(forKey: "recordColor") as? Bool ?? true,
                "fpsAverage": fps.isEmpty ? 0 : fps.reduce(0, +) / Double(fps.count),
                "fpsLowest": fps.min() ?? 0,
                "phoneTemperature": coordinator.worstThermal.name,
            ], nextTo: url)
            // thumbnail off the main thread, it reads the scan back off disk
            Task.detached { ScanStore.makeThumbnail(for: url) }
            // start fresh so the next scan doesn't carry this one's frames,
            // same as Clear. the recorder copies the frames out before it
            // clears them, both happen in order on its queue
            coordinator.reset()
            recordedBefore = 0
            lastSaveTick = Date()
            // swap the check mark back once the time is up
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if let t = lastSaveTick, Date().timeIntervalSince(t) >= 1.5 {
                    lastSaveTick = nil
                }
            }
        } catch {
            print("save failed: \(error)")
        }
    }
}

#Preview {
    ContentView()
}
