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

    var body: some View {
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
            .overlay(alignment: .topTrailing) {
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

#Preview {
    ContentView()
}
