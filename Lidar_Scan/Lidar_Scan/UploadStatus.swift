//
//  UploadStatus.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import Foundation

/// One scan as the server lists it (GET /api/scans). Field names match the
/// server's JSON so Decodable can fill them in without any extra mapping.
nonisolated struct RemoteScan: Decodable {
    let id: Int
    let name: String       // the file's date name, how scans get matched up
    let title: String      // empty if untitled
    let has_mesh: Bool
    let uploaded_at: Date  // server sends 2026-12-01T15:12:01Z

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// What the upload button should say for a scan.
nonisolated enum UploadStatus {
    case notUploaded  // "Upload"
    case upToDate     // "Uploaded", greyed out
    case meshNewer    // "Upload mesh", the phone has a mesh the site doesn't
    case renamed      // "Update", renamed on the phone since uploading

    /// objModified is when the scan's .obj was last written (nil = no mesh),
    /// remote is the server's copy (nil = not on the site). Only the mesh
    /// can go stale, the .scan never changes once it's saved. The server
    /// rounds uploaded_at up to the whole second so a mesh saved right
    /// before an upload doesn't look newer than it.
    /// title is the phone's name for it (nil = untitled), the site keeps
    /// whatever name was sent with the last upload.
    static func of(objModified: Date?, remote: RemoteScan?, title: String? = nil) -> UploadStatus {
        guard let remote else { return .notUploaded }
        if let objModified, !remote.has_mesh || objModified > remote.uploaded_at { return .meshNewer }
        if (title ?? "") != remote.title { return .renamed }
        return .upToDate
    }
}
