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
    @State private var pulling = false
    @State private var showSignIn = false
    @State private var message: String?

    // what's on the site, by scan name, for the "uploaded" tag. nil when
    // signed out or offline, then the tag just doesn't show
    @State private var remote: [String: RemoteScan]?
    // bumped to make the rows redraw, after missing thumbnails are made and
    // when coming back from the viewer (rows read titles and meshes off
    // disk, so SwiftUI can't tell a rename or remesh happened)
    @State private var refresh = 0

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
                            row(url)
                        }
                    }
                    .onDelete { indexSet in
                        for i in indexSet {
                            try? ScanStore.delete(scans[i])
                        }
                        scans.remove(atOffsets: indexSet)
                    }
                }
                .id(refresh)
            }
        }
        .navigationTitle("Scans")
        .onAppear {
            scans = ScanStore.list()
            refresh += 1
            makeMissingThumbnails()
            Task { remote = await ScanServer.remoteScans() }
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
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    AccountView()
                } label: {
                    Label("Account", systemImage: "person.crop.circle")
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

    // thumbnail, title, date and point count, then the tags
    private func row(_ url: URL) -> some View {
        let title = ScanStore.title(of: url)
        let onSite = remote?[url.deletingPathExtension().lastPathComponent] != nil
        let hasMesh = FileManager.default.fileExists(atPath: ScanStore.sibling(url, "obj").path)
        return HStack(spacing: 12) {
            // tiny png next to the scan, grey square until it's made
            Group {
                if let image = UIImage(contentsOfFile: ScanStore.thumbnailURL(for: url).path) {
                    Image(uiImage: image).resizable()
                } else {
                    Color(white: 0.23)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(title ?? ScanStore.defaultTitle)
                    .foregroundStyle(title == nil ? .secondary : .primary)
                    .lineLimit(1)
                Text("\(ScanStore.displayDate(for: url)) · \(ScanStore.pointCount(of: url).formatted()) pts")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    if hasMesh { tag("mesh", .secondary) }
                    if onSite { tag("uploaded", .green) }
                }
            }
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: .capsule)
    }

    // older scans (and anything saved before thumbnails existed) get one
    // made in the background the first time the list opens
    private func makeMissingThumbnails() {
        let missing = scans.filter { !FileManager.default.fileExists(atPath: ScanStore.thumbnailURL(for: $0).path) }
        guard !missing.isEmpty else { return }
        Task {
            await Task.detached { missing.forEach(ScanStore.makeThumbnail) }.value
            refresh += 1
        }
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
            remote = await ScanServer.remoteScans()
            pulling = false
        }
    }
}

#Preview {
    NavigationStack {
        ScanLibraryView()
    }
}
