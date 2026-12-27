//
//  ScanServer.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import Foundation
import Security

/// Talks to the scan server (server/app.py) so scans can go up to the site
/// and come back down on another phone. Everything else in the app works
/// without signing in, only this needs an account.
///
/// Signing in gets back a token, which gets saved in the Keychain and sent
/// with every upload / download so the server knows whose scans they are.
enum ScanServer {
    // the GCP VM's static IP, see server/setup.sh
    static let baseURL = URL(string: "https://34.169.108.230")!

    enum ScanServerError: LocalizedError {
        case badLogin, emailTaken, signupsClosed, notSignedIn, server(Int)

        var errorDescription: String? {
            switch self {
            case .badLogin: "Wrong email or password."
            case .emailTaken: "That email already has an account."
            case .signupsClosed: "Sign ups are closed."
            case .notSignedIn: "Signed out, sign in again."
            case .server(let code): "Server error (\(code))."
            }
        }
    }

    static var isSignedIn: Bool { token != nil }

    // which account, for the settings page. not secret so plain
    // UserDefaults is fine, the token is what actually signs you in
    private(set) static var email: String? {
        get { UserDefaults.standard.string(forKey: "scanServerEmail") }
        set { UserDefaults.standard.set(newValue, forKey: "scanServerEmail") }
    }

    static func signUp(email: String, password: String) async throws {
        try await account("signup", email: email, password: password)
    }

    static func signIn(email: String, password: String) async throws {
        try await account("login", email: email, password: password)
    }

    // tells the server to forget the token too, but signs out on the phone
    // even if that fails (no internet etc)
    static func signOut() async {
        if token != nil {
            _ = try? await send(authed("api/logout", method: "POST"))
        }
        token = nil
        email = nil
    }

    /// Every scan on the account, keyed by its date name so the library and
    /// viewer can look theirs up. nil when signed out or anything goes wrong
    /// (no internet etc), which just means "don't know", not an error.
    static func remoteScans() async -> [String: RemoteScan]? {
        guard let request = try? authed("api/scans"),
              let (data, code) = try? await send(request), code == 200,
              let list = try? RemoteScan.decoder.decode([RemoteScan].self, from: data) else { return nil }
        return Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Sends a scan up, plus its mesh files if it has them. Uploading the
    /// same scan again just replaces it on the server.
    static func upload(scan url: URL) async throws {
        var request = try authed("api/scans", method: "POST")
        // multipart/form-data is how browsers send files in a form. each
        // part gets a header saying its name, separated by a random line
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func part(_ name: String, filename: String? = nil, _ data: Data) {
            var header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\""
            if let filename { header += "; filename=\"\(filename)\"" }
            body.append(Data((header + "\r\n\r\n").utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        let name = url.deletingPathExtension().lastPathComponent
        part("name", Data(name.utf8))
        if let title = ScanStore.title(of: url) {
            part("title", Data(title.utf8))
        }
        for ext in ["scan", "obj", "stl"] {
            let file = url.deletingPathExtension().appendingPathExtension(ext)
            if let data = try? Data(contentsOf: file) {
                part(ext, filename: file.lastPathComponent, data)
            }
        }
        body.append(Data("--\(boundary)--\r\n".utf8))

        let (_, code) = try await send(request, body: body)
        guard code == 201 else { throw ScanServerError.server(code) }
    }

    /// Downloads every scan on the account that this phone doesn't have yet.
    /// Returns how many it got.
    static func pullMissing() async throws -> Int {
        let (data, code) = try await send(authed("api/scans"))
        guard code == 200 else { throw ScanServerError.server(code) }
        let remote = try RemoteScan.decoder.decode([RemoteScan].self, from: data)

        var pulled = 0
        for scan in remote {
            // the name turns into a filename, so don't let a weird one
            // point outside the scans folder
            guard !scan.name.isEmpty, !scan.name.contains("/"), !scan.name.hasPrefix(".") else { continue }
            let url = ScanStore.url(forName: scan.name)
            if FileManager.default.fileExists(atPath: url.path) { continue }

            // mesh first, .scan last. the library only lists .scan files, so
            // if this dies halfway the scan just doesn't show up yet instead
            // of showing up without its mesh
            let exts = (scan.has_mesh ? ["obj", "stl"] : []) + ["scan"]
            for ext in exts {
                let (file, code) = try await send(authed("api/scans/\(scan.id)/file.\(ext)"))
                // the server only 404s an stl if it never got one
                if code == 404 && ext == "stl" { continue }
                guard code == 200 else { throw ScanServerError.server(code) }
                let dest = url.deletingPathExtension().appendingPathExtension(ext)
                try file.write(to: dest, options: .atomic)
                // the library sorts and labels by modified date, so set it to
                // when the scan was made instead of right now
                if let date = scanDate(scan.name) {
                    try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: dest.path)
                }
            }
            // name and thumbnail come along too
            try? ScanStore.setTitle(scan.title, for: url)
            ScanStore.makeThumbnail(for: url)
            pulled += 1
        }
        return pulled
    }

    // ---- under the hood ----

    private static func account(_ route: String, email: String, password: String) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/\(route)"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = try JSONEncoder().encode(["email": email, "password": password])
        let (data, code) = try await send(request, body: body)
        switch code {
        case 200:
            struct Reply: Decodable { let token: String }
            token = try JSONDecoder().decode(Reply.self, from: data).token
            self.email = email
        case 401: throw ScanServerError.badLogin
        case 403: throw ScanServerError.signupsClosed
        case 409: throw ScanServerError.emailTaken
        default: throw ScanServerError.server(code)
        }
    }

    // a request with the saved token on it, or notSignedIn if there isn't one
    private static func authed(_ route: String, method: String = "GET") throws -> URLRequest {
        guard let token else { throw ScanServerError.notSignedIn }
        var request = URLRequest(url: baseURL.appendingPathComponent(route))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    // sends it and gives back the body and status code. a 401 means the
    // server doesn't know our token anymore, so forget it so the sign in
    // sheet shows up again
    private static func send(_ request: URLRequest, body: Data? = nil) async throws -> (Data, Int) {
        let (data, response) = if let body {
            try await URLSession.shared.upload(for: request, from: body)
        } else {
            try await URLSession.shared.data(for: request)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && request.value(forHTTPHeaderField: "Authorization") != nil {
            token = nil
            email = nil
            throw ScanServerError.notSignedIn
        }
        return (data, code)
    }

    // scan names are when they were saved, like 2026-12-01T15-12-00Z
    // (ScanStore.save swaps the colons for dashes)
    private static func scanDate(_ name: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        return f.date(from: name)
    }

    // the token lives in the Keychain instead of UserDefaults since it's
    // basically a password. generic password item, looked up by service +
    // account name
    private static let keychainQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "scan-server",
        kSecAttrAccount as String: "token",
    ]

    private static var token: String? {
        get {
            var query = keychainQuery
            query[kSecReturnData as String] = true
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(keychainQuery as CFDictionary)
            guard let newValue else { return }
            var item = keychainQuery
            item[kSecValueData as String] = Data(newValue.utf8)
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
