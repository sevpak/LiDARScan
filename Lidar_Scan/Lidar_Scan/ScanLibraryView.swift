//
//  ScanLibraryView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/28/26.
//

import SwiftUI

/// List of every saved scan. Tap one to open it, swipe left to delete.
/// Deleting here only deletes it off this phone, never off the site.
struct ScanLibraryView: View {
    @State private var scans: [URL] = []

    // pulling scans down from the account on the site
    @State private var signedIn = ScanServer.isSignedIn
    @State private var pulling = false
    @State private var showSignIn = false
    @State private var message: String?

    var body: some View {
        Group {
            if scans.isEmpty {
                ContentUnavailableView("No saved scans", systemImage: "square.stack.3d.up.slash")
            } else {
                List {
                    ForEach(scans, id: \.self) { url in
                        NavigationLink {
                            ScanViewerView(url: url)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ScanStore.displayDate(for: url))
                                    .font(.body)
                                Text("\(ScanStore.pointCount(of: url)) points")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { indexSet in
                        for i in indexSet {
                            try? ScanStore.delete(scans[i])
                        }
                        scans.remove(atOffsets: indexSet)
                    }
                }
            }
        }
        .navigationTitle("Scans")
        .onAppear {
            scans = ScanStore.list()
            signedIn = ScanServer.isSignedIn
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if pulling {
                    ProgressView()
                } else {
                    Button {
                        if ScanServer.isSignedIn { pull() } else { showSignIn = true }
                    } label: {
                        Label("Download from account", systemImage: "icloud.and.arrow.down")
                    }
                }
            }
            if signedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sign out") {
                        Task {
                            await ScanServer.signOut()
                            signedIn = false
                        }
                    }
                }
            }
        }
        // carries on with the pull once you're signed in
        .sheet(isPresented: $showSignIn) { SignInView { pull() } }
        .alert(message ?? "", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {}
    }

    private func pull() {
        pulling = true
        Task {
            do {
                let n = try await ScanServer.pullMissing()
                message = n == 0 ? "Already have everything" : "Pulled \(n) scan\(n == 1 ? "" : "s")"
            } catch {
                message = "Download failed. \(error.localizedDescription)"
            }
            scans = ScanStore.list()
            signedIn = ScanServer.isSignedIn
            pulling = false
        }
    }
}

#Preview {
    NavigationStack {
        ScanLibraryView()
    }
}
