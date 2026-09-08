//
//  ContentView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 9/8/26.
//

import SwiftUI

struct ContentView: View {
    var body: some View {
        ARScanView()
            .ignoresSafeArea()
    }
}

#Preview {
    ContentView()
}
