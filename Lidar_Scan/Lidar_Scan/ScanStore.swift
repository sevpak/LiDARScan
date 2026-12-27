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
    // only the Mac check (tools/app_check.swift) sets this, so it can work in
    // a temp folder instead of real scans
    nonisolated(unsafe) static var folderOverride: URL?
    private static var folder: URL { folderOverride ?? appFolder }

    // a scans folder inside the app's Documents folder. made the first time
    // it's used so a fresh install doesn't crash
    private static let appFolder: URL = {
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

    // nonisolated so thumbnails can be made off the main thread
    nonisolated static func load(_ url: URL) throws -> [simd_float3] {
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
        // the recorded frames, color images, info, mesh files, title and
        // thumbnail for this scan, if there are any
        for ext in ["frames", "color", "info", "obj", "stl", "json", "png"] {
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension(ext))
        }
    }

    // ---- titles ----
    // the name you type when saving. the file keeps its date name since
    // sorting, dates and matching with the server all use it, the title just
    // sits next to it in X.json like {"title": "Desk lamp"}

    static let defaultTitle = "Untitled scan"

    private struct Meta: Codable { var title: String }

    // nil if it was never named (or the name was blank)
    static func title(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: sibling(url, "json")),
              let meta = try? JSONDecoder().decode(Meta.self, from: data),
              !meta.title.isEmpty else { return nil }
        return meta.title
    }

    // blank or nil takes the name away, so it goes back to untitled. cut to
    // 100 characters since that's all the server keeps
    static func setTitle(_ title: String?, for url: URL) throws {
        let trimmed = String((title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").prefix(100))
        let file = sibling(url, "json")
        if trimmed.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else {
            try JSONEncoder().encode(Meta(title: trimmed)).write(to: file, options: .atomic)
        }
    }

    // how many scans and how much space everything in the folder takes,
    // frames included, for the settings page
    static func storageSummary() -> (count: Int, bytes: Int64) {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        let bytes = urls.reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return (urls.filter { $0.pathExtension == "scan" }.count, bytes)
    }

    // ---- thumbnails ----

    nonisolated static func thumbnailURL(for url: URL) -> URL { sibling(url, "png") }

    // draws X.png from the scan's points. nonisolated so the library can
    // make them for old scans in the background without freezing the list.
    // a thumbnail is just nice to have, so any error is ignored
    nonisolated static func makeThumbnail(for url: URL) {
        guard let points = try? load(url), let png = Thumbnail.png(for: points) else { return }
        try? png.write(to: thumbnailURL(for: url), options: .atomic)
    }

    // X.scan -> X.json, X.png etc
    nonisolated static func sibling(_ url: URL, _ ext: String) -> URL {
        url.deletingPathExtension().appendingPathExtension(ext)
    }

    // ---- which build made it ----

    // which build of the app this is. version only changes when a PR gets
    // merged (set in Xcode under General > Version), so test builds in
    // between share a number. built tells those apart: it's when the app
    // file itself was made, read off its date on disk
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
    static var appBuilt: Date {
        guard let exe = Bundle.main.executableURL,
              let values = try? exe.resourceValues(forKeys: [.contentModificationDateKey]),
              let date = values.contentModificationDate else { return Date() }
        return date
    }

    // a small text file next to a scan saying what made it, so scans from
    // different builds or settings can be told apart later. JSON so the
    // Python tools can read it too. its own file instead of going in X.json
    // with the title, since renaming rewrites X.json with just the title
    // and clearing the name deletes it
    static func writeInfo(_ info: [String: Any], nextTo url: URL) {
        var all = info
        all["version"] = appVersion
        all["built"] = ISO8601DateFormatter().string(from: appBuilt)
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: sibling(url, "info"), options: .atomic)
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
