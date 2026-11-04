//
//  ScanLibraryView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/28/26.
//

import SwiftUI

/// List of every saved scan. Tap one to open it, swipe left to delete.
struct ScanLibraryView: View {
    @State private var scans: [URL] = []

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
        .onAppear { scans = ScanStore.list() }
    }
}

#Preview {
    NavigationStack {
        ScanLibraryView()
    }
}
