//
//  AccountView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import SwiftUI

/// Account & settings page, from the person button in the library. Shows
/// which account you're signed in with (or the sign in form), the ICP
/// meshing setting, the color recording setting, how much space scans take
/// on the phone, and which build this is.
struct AccountView: View {
    @State private var email = ScanServer.email
    @State private var signedIn = ScanServer.isSignedIn
    @State private var working = false
    @AppStorage("useICP") private var useICP = false
    @AppStorage("recordColor") private var recordColor = true

    private let storage = ScanStore.storageSummary()

    var body: some View {
        Form {
            if signedIn {
                Section("Account") {
                    LabeledContent("Signed in as", value: email ?? "unknown")
                    Link("Site", destination: ScanServer.baseURL)
                    Button("Sign out", role: .destructive) {
                        Task {
                            await ScanServer.signOut()
                            refresh()
                        }
                    }
                }
            } else {
                SignInForm(working: $working) { refresh() }
            }

            Section {
                Toggle("Line up frames (ICP)", isOn: $useICP)
            } header: {
                Text("Meshing")
            } footer: {
                Text("Lines the frames up with each other. Flattens floors and walls a lot, but can wash out thin parts like chair spokes. Slower.")
            }

            Section {
                Toggle("Record color", isOn: $recordColor)
            } header: {
                Text("Scanning")
            } footer: {
                Text("Saves the camera image with each frame for lining up and sharpening scans later. About 100 MB more per scan.")
            }

            Section("Storage") {
                LabeledContent("Scans on this phone",
                               value: "\(storage.count) · \(ByteCountFormatter.string(fromByteCount: storage.bytes, countStyle: .file))")
            }

            // which build is on the phone, see ScanStore.appVersion
            Section("About") {
                LabeledContent("Version", value: ScanStore.appVersion)
                LabeledContent("Built", value: ScanStore.appBuilt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .navigationTitle("Account & Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func refresh() {
        email = ScanServer.email
        signedIn = ScanServer.isSignedIn
    }
}

#Preview {
    NavigationStack {
        AccountView()
    }
}
