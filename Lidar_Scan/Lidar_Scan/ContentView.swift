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

    var body: some View {
        ARScanView(coordinator: coordinator)
            .ignoresSafeArea()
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
                .padding()
            }
    }
}

#Preview {
    ContentView()
}
