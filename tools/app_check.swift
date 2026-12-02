// checks for the app code that isn't screens (titles, thumbnails, upload
// status), built and run on the Mac by app_check.sh. everything happens in
// a temp folder so it never touches real scans

import Foundation
import simd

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
}
