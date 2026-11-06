//
//  ContentView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 9/8/26.
//

import SwiftUI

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

    var body: some View {
        NavigationStack {
            ARScanView(coordinator: coordinator)
                .ignoresSafeArea()
                .overlay {
                    // the brush, only points inside this circle get scanned.
                    // ignoresSafeArea so it's centered on the same full screen
                    // the camera view fills, and no hit testing so taps go
                    // through to the buttons
                    Circle()
                        .stroke(.white.opacity(0.8), lineWidth: 2)
                        .frame(width: brushRadius * 2, height: brushRadius * 2)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .top) {
                    // only matters while recording, since that's when frames
                    // are getting skipped
                    if isRecording, let trackingHint {
                        Text(trackingHint)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .glassEffect()
                            .padding()
                    }
                }
                .onAppear {
                    coordinator.onTrackingHint = { trackingHint = $0 }
                }
                .overlay(alignment: .topLeading) {
                    NavigationLink {
                        ScanLibraryView()
                    } label: {
                        Label("Library", systemImage: "square.stack.3d.up")
                            .labelStyle(.iconOnly)
                            .padding(3)
                    }
                    .buttonStyle(.glass)
                    .padding()
                }
                .overlay(alignment: .topTrailing) {
                    HStack {
                        // show save whenever we're stopped. SwiftUI can't see
                        // the points inside the coordinator, so it wouldn't
                        // know to show the button once some came in. saving
                        // with 0 points just makes an empty scan you can
                        // swipe away in the library
                        if !isRecording {
                            Button {
                                saveScan()
                            } label: {
                                Label("Save",
                                      systemImage: showSavedCheck ? "checkmark" : "square.and.arrow.down")
                                    .labelStyle(.iconOnly)
                                    .padding(3)
                            }
                            .buttonStyle(.glass)
                        }

                        Button {
                            coordinator.reset()
                        } label: {
                            // icon only on screen, VoiceOver still reads "Reset".
                            // extra padding makes the glass bubble a bit bigger than
                            // the default, tune by eye
                            Label("Reset", systemImage: "arrow.counterclockwise")
                                .labelStyle(.iconOnly)
                                .padding(3)
                        }
                        .buttonStyle(.glass)
                    }
                    .padding()
                }
                .overlay(alignment: .bottom) {
                    VStack {
                        // brush size, in screen points. range is a guess, tune by eye
                        Slider(value: $brushRadius, in: 40...180) {
                            Text("Brush size")
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .glassEffect()
                        .padding(.horizontal, 40)
                        .onChange(of: brushRadius) {
                            coordinator.brushRadius = brushRadius
                        }

                        Button {
                            isRecording.toggle()
                            coordinator.isRecording = isRecording
                        } label: {
                            // red dot means tap to record, square means tap to stop,
                            // same idea as the camera app
                            Label(isRecording ? "Stop recording" : "Start recording",
                                  systemImage: isRecording ? "stop.fill" : "record.circle")
                                .labelStyle(.iconOnly)
                                .font(.largeTitle)
                                .foregroundStyle(.red)
                                .padding(6)
                        }
                        .buttonStyle(.glass)
                    }
                    .padding()
                }
        }
    }

    private var showSavedCheck: Bool {
        guard let t = lastSaveTick else { return false }
        return Date().timeIntervalSince(t) < 1.5
    }

    private func saveScan() {
        do {
            let url = try ScanStore.save(coordinator.points)
            coordinator.recorder.save(nextTo: url)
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
