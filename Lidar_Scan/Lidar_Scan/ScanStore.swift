//
//  ScanStore.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/28/26.
//

import Foundation
import simd

/// Saves scans to disk and reads them back. Each scan is one file holding
/// the raw bytes of its points, nothing else. The point count is just the
/// file size divided by the size of one point.
enum ScanStore {
    // a scans folder inside the app's Documents folder. made the first time
    // it's used so a fresh install doesn't crash
    private static let folder: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("scans", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    // simd_float3 is padded out to 16 bytes, not 12, so use .stride on both
    // save and load or the points come back scrambled
    @discardableResult
    static func save(_ points: [simd_float3]) throws -> URL {
        // filename is when it was saved. colons swapped for dashes since
        // they're annoying in filenames
        let name = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent("\(name).scan")
        let data = points.withUnsafeBufferPointer { Data(buffer: $0) }
        // atomic writes to a temp file first, so the app dying mid save
        // doesn't leave half a scan
        try data.write(to: url, options: .atomic)
        return url
    }

    // where a scan with this name lives, for scans pulled down from the
    // server so they land in the same folder as ones made on this phone
    static func url(forName name: String) -> URL {
        folder.appendingPathComponent("\(name).scan")
    }

    // every saved scan, newest first
    static func list() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension == "scan" }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return l > r
            }
    }

    static func load(_ url: URL) throws -> [simd_float3] {
        let data = try Data(contentsOf: url)
        let count = data.count / MemoryLayout<simd_float3>.stride
        var out = [simd_float3](repeating: .zero, count: count)
        _ = out.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return out
    }

    // reads the file size without opening it, so the list can show point
    // counts without loading every scan
    static func pointCount(of url: URL) -> Int {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return size / MemoryLayout<simd_float3>.stride
    }

    static func delete(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
        // the recorded frames and mesh files for this scan, if there are any
        for ext in ["frames", "obj", "stl"] {
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension(ext))
        }
    }

    // label for the list row. uses the file's modified date so we don't
    // have to parse the filename back into a date
    static func displayDate(for url: URL) -> String {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df.string(from: date)
    }
}
