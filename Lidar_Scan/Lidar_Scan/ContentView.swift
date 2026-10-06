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
    }
}

#Preview {
    ContentView()
}
