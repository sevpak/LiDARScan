// checks for the app code that isn't screens (titles, thumbnails, upload
// status), built and run on the Mac by app_check.sh. everything happens in
// a temp folder so it never touches real scans

import Foundation
import simd
import ImageIO

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FAIL: \(what)"); exit(1) }
}

// a fresh empty scans folder for each check
func tempFolder() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    ScanStore.folderOverride = dir
    return dir
}

func files(in dir: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
}

@main
struct AppCheck {
    static func main() throws {
        try testTitles()
        testThumbnail()
        try testUploadStatus()
        print("ok")
    }

    static func testTitles() throws {
        let dir = tempFolder()
        let url = try ScanStore.save([simd_float3(0, 0, 0), simd_float3(1, 1, 1)])
        let base = url.deletingPathExtension().lastPathComponent
        check(ScanStore.title(of: url) == nil, "new scan has no title")

        try ScanStore.setTitle("Desk lamp", for: url)
        check(ScanStore.title(of: url) == "Desk lamp", "title saved")

        try ScanStore.setTitle("  ", for: url)
        check(ScanStore.title(of: url) == nil, "blank title clears it")
        check(files(in: dir) == ["\(base).scan"], "blank title removes the json")

        let weird = "../\"🙂"
        try ScanStore.setTitle(weird, for: url)
        check(ScanStore.title(of: url) == weird, "weird title round trips")
        check(files(in: dir) == ["\(base).json", "\(base).scan"], "title never ends up in a filename")
        check(ScanStore.storageSummary().count == 1, "storage counts one scan")
        check(ScanStore.storageSummary().bytes > 32, "storage counts bytes of every file")

        FileManager.default.createFile(atPath: dir.appendingPathComponent("\(base).png").path, contents: Data([1]))
        try ScanStore.delete(url)
        check(files(in: dir).isEmpty, "delete removes scan, json and png")
    }

    // decodes a png and gives back its size and raw RGBA pixels
    static func pixels(_ png: Data) -> (w: Int, h: Int, rgba: [UInt8])? {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = CGContext(data: &buf, width: img.width, height: img.height, bitsPerComponent: 8,
                            bytesPerRow: img.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return (img.width, img.height, buf)
    }

    static func testThumbnail() {
        // a flat horizontal line of points through the middle
        let line = (0..<1000).map { simd_float3(Float($0) / 1000, 0.5, 0) }
        guard let png = Thumbnail.png(for: line), let img = pixels(png) else {
            return check(false, "thumbnail decodes")
        }
        check(img.w == 96 && img.h == 96, "thumbnail is 96x96")
        // the line should come out as cyan pixels along the middle row
        // (dead centre of 96 rows is between 47 and 48, either is fine)
        let cyan = (47...48).contains { row in (0..<96).contains { x in
            let i = (row * 96 + x) * 4
            return img.rgba[i] < 40 && img.rgba[i + 1] > 200 && img.rgba[i + 2] > 200
        } }
        check(cyan, "line shows as cyan across the middle")

        for points in [[], [simd_float3(1, 2, 3)]] {
            let small = Thumbnail.png(for: points).flatMap(pixels)
            check(small?.w == 96 && small?.h == 96, "\(points.count) points still makes a 96x96 thumbnail")
        }

        // saving one next to a scan
        let dir = tempFolder()
        let url = try! ScanStore.save(line)
        ScanStore.makeThumbnail(for: url)
        check(ScanStore.thumbnailURL(for: url) == dir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".png"),
              "thumbnail sits next to the scan")
        check(FileManager.default.fileExists(atPath: ScanStore.thumbnailURL(for: url).path), "makeThumbnail writes X.png")

        let big = (0..<100_000).map { _ in simd_float3(.random(in: -1...1), .random(in: -1...1), .random(in: -1...1)) }
        check((Thumbnail.png(for: big)?.count ?? .max) < 20_000, "100k points thumbnail under 20 KB")
    }

    static func testUploadStatus() throws {
        let json = Data(#"[{"id":1,"name":"n","title":"t","has_mesh":true,"uploaded_at":"2026-12-01T15:12:01Z"}]"#.utf8)
        let list = try RemoteScan.decoder.decode([RemoteScan].self, from: json)
        check(list.count == 1 && list[0].title == "t" && list[0].has_mesh, "list decodes")
        let up = list[0].uploaded_at
        check(up == ISO8601DateFormatter().date(from: "2026-12-01T15:12:01Z"), "uploaded_at decodes")

        func remote(mesh: Bool) -> RemoteScan {
            RemoteScan(id: 1, name: "n", title: "", has_mesh: mesh, uploaded_at: up)
        }
        // renamed on the phone after uploading, the site still has the old name
        let named = RemoteScan(id: 1, name: "n", title: "Desk", has_mesh: false, uploaded_at: up)
        check(UploadStatus.of(objModified: nil, remote: named, title: "Desk") == .upToDate, "same name is up to date")
        check(UploadStatus.of(objModified: nil, remote: named, title: "Lamp") == .renamed, "rename after upload")
        check(UploadStatus.of(objModified: nil, remote: named, title: nil) == .renamed, "title cleared after upload")
        // the server keeps 100 characters, so the phone has to as well or a
        // long name would read as renamed forever
        let dir = tempFolder()
        let url = try ScanStore.save([])
        try ScanStore.setTitle(String(repeating: "a", count: 150), for: url)
        check(ScanStore.title(of: url)?.count == 100, "title capped at 100 like the server")
        try? FileManager.default.removeItem(at: dir)
        check(UploadStatus.of(objModified: nil, remote: nil) == .notUploaded, "not on the site")
        check(UploadStatus.of(objModified: up, remote: nil) == .notUploaded, "not on the site even with a mesh")
        check(UploadStatus.of(objModified: nil, remote: remote(mesh: false)) == .upToDate, "no mesh anywhere")
        check(UploadStatus.of(objModified: up, remote: remote(mesh: false)) == .meshNewer, "site has no mesh yet")
        check(UploadStatus.of(objModified: up - 10, remote: remote(mesh: true)) == .upToDate, "mesh from before the upload")
        // server rounds uploaded_at up to the second, so a mesh saved 0.4s
        // before the upload (same second) has to still count as up to date
        check(UploadStatus.of(objModified: up - 0.4, remote: remote(mesh: true)) == .upToDate, "same second as upload")
        check(UploadStatus.of(objModified: up + 5, remote: remote(mesh: true)) == .meshNewer, "remeshed after upload")
    }
}
