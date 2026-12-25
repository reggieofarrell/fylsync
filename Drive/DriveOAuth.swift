import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

private let driveScope = "https://www.googleapis.com/auth/drive"

private struct GoogleClient: Codable {
    let client_id: String
    let client_secret: String

    static func imported(_ url: URL) throws -> GoogleClient {
        struct File: Decodable { let installed: GoogleClient }
        guard url.isFileURL,
              let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let size = info.fileSize, size < 65536,
              let data = try? Data(contentsOf: url), data.count < 65536,
              let client = try? JSONDecoder().decode(File.self, from: data).installed,
              client.client_id.hasSuffix(".apps.googleusercontent.com"),
              !client.client_secret.isEmpty else {
            throw FylSyncError("Choose the downloaded Google OAuth Desktop app JSON file.")
        }
        return client
    }
}

// This is a local, non-synchronizing Keychain item. No tokens go into jobs,
// preferences, log messages or the project folder.
private struct GoogleCredential: Codable {
    let client: GoogleClient
    let refresh: String

    static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "FylSync.GoogleDrive.OAuth",
        kSecAttrAccount as String: "desktop",
        kSecAttrSynchronizable as String: false
    ]

    static func load() throws -> GoogleCredential {
        var query = Self.query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let cred = try? JSONDecoder().decode(Self.self, from: data) else {
            throw FylSyncError("Connect Google Drive or allow access to its Keychain item.")
        }
        return cred
    }

    func save() throws {
        let value = [kSecValueData as String: try JSONEncoder().encode(self)]
        var status = SecItemUpdate(Self.query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = Self.query
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecAttrLabel as String] = "FylSync – Google Drive"
            item[kSecValueData as String] = value[kSecValueData as String]
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw FylSyncError("Could not save authorization in Keychain.") }
    }
}

extension GoogleDrive {
    static var isConnected: Bool {
        SecItemCopyMatching(GoogleCredential.query as CFDictionary, nil) == errSecSuccess
    }

    static func disconnect() throws {
        let status = SecItemDelete(GoogleCredential.query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FylSyncError("Could not remove the Drive credential from Keychain.")
        }
    }

    static func connect(clientJSON: URL, cancelled: () -> Bool = { false }) throws {
        let client = try GoogleClient.imported(clientJSON)
        let tokens = try authorize(client, offline: true, cancelled: cancelled)
        guard let refresh = tokens.refresh_token, !refresh.isEmpty else {
            throw FylSyncError("Google did not grant offline access. Reconnect and allow Drive access.")
        }
        try driveCheck(cancelled)
        try GoogleCredential(client: client, refresh: refresh).save()
    }

    // Only from the explicit second-account option in the transfer test.
    // Reuse the desktop client, never replace the primary account in Keychain.
    func diagnosticPeer(folder: String, cancelled: @escaping Cancelled) throws -> GoogleDrive {
        try driveCheck(cancelled)
        let client = try GoogleCredential.load().client
        let token = try Self.authorize(client, offline: false, cancelled: cancelled).access_token
        try driveCheck(cancelled)
        let peer = try GoogleDrive(folder: folder, transport: DriveHTTP(), access: { token }, cancelled: cancelled)
        guard peer.identity != identity else {
            throw FylSyncError("Select a different test account for the second sign-in. No test file was created.")
        }
        return peer
    }

    private static func authorize(_ client: GoogleClient, offline: Bool, cancelled: Cancelled) throws -> GoogleTokens {
        let listener = try OAuthListener()
        let state = try randomKey()
        let verifier = try randomKey()
        let challenge = encodeKey(Data(SHA256.hash(data: Data(verifier.utf8))))
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            .init(name: "client_id", value: client.client_id),
            .init(name: "redirect_uri", value: listener.redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: driveScope),
            .init(name: "access_type", value: offline ? "offline" : "online"),
            .init(name: "prompt", value: "consent select_account"),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256")
        ]
        try driveCheck(cancelled)
        guard !Thread.isMainThread, let destination = url.url,
              DispatchQueue.main.sync(execute: { NSWorkspace.shared.open(destination) }) else {
            throw FylSyncError("Could not start Google sign-in in your browser.")
        }
        let code = try listener.wait(for: state, cancelled: cancelled)
        let tokens = try GoogleTokens.fetch(client, [
            "grant_type": "authorization_code", "code": code,
            "redirect_uri": listener.redirect, "code_verifier": verifier
        ], cancelled)
        try driveCheck(cancelled)
        return tokens
    }
}

private func encodeKey(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

private func randomKey() throws -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
        throw FylSyncError("Could not start secure Google sign-in.")
    }
    return encodeKey(Data(bytes))
}

private struct GoogleTokens: Decodable {
    let access_token: String
    let expires_in: Int
    let refresh_token: String?
    let scope: String?
    let token_type: String

    static func fetch(_ client: GoogleClient, _ params: [String: String],
                      _ cancelled: () -> Bool) throws -> Self {
        var fields = params
        fields["client_id"] = client.client_id
        fields["client_secret"] = client.client_secret
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let form = fields.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }.joined(separator: "&")
        request.httpBody = Data(form.utf8)
        let result = try DriveHTTP().send(request, limit: 65536, cancelled: cancelled)
        guard result.status == 200,
              let tokens = try? JSONDecoder().decode(Self.self, from: result.body),
              tokens.token_type.lowercased() == "bearer",
              !tokens.access_token.isEmpty, tokens.expires_in > 0 else {
            throw FylSyncError("Google sign-in failed. Check the OAuth client and reconnect Google Drive.")
        }
        // OAuth can omit scope when the granted scope matches the request.
        // A narrower grant could make existing files appear to be absent.
        if let granted = tokens.scope, !granted.split(separator: " ").contains(Substring(driveScope)) {
            throw FylSyncError("Google did not grant the requested Drive access. Reconnect before comparing.")
        }
        return tokens
    }
}

func driveTokenProvider(cancelled: @escaping Cancelled) throws -> () throws -> String {
    let credential = try GoogleCredential.load()
    var until = DispatchTime.now()
    var token = ""
    return {
        if DispatchTime.now() >= until {
            let tokens = try GoogleTokens.fetch(credential.client, [
                "grant_type": "refresh_token", "refresh_token": credential.refresh
            ], cancelled)
            until = .now() + .seconds(max(0, tokens.expires_in - 90))
            token = tokens.access_token
        }
        return token
    }
}

// A one-use IPv4 loopback socket. Bind before opening the browser and accept
// only this exact host, port, callback path and high-entropy state.
private final class OAuthListener {
    private let socketFD: Int32
    let host: String
    var redirect: String { "http://" + host + "/" }

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(addr.sin_len)
        let ready = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                fd >= 0 && bind(fd, $0, length) == 0 && listen(fd, 4) == 0 &&
                    getsockname(fd, $0, &length) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0
            }
        }
        guard ready else {
            if fd >= 0 { close(fd) }
            throw FylSyncError("Could not open a local Google sign-in callback.")
        }
        socketFD = fd
        host = "127.0.0.1:" + String(UInt16(bigEndian: addr.sin_port))
    }

    deinit { close(socketFD) }

    func wait(for state: String, cancelled: () -> Bool) throws -> String {
        let deadline = DispatchTime.now() + .seconds(300)
        while DispatchTime.now() < deadline {
            try driveCheck(cancelled)
            var watch = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
            guard poll(&watch, 1, 200) > 0 else { continue }
            let fd = accept(socketFD, nil, nil)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var one: Int32 = 1
            guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0 else { continue }
            var input = Data()
            let end = DispatchTime.now() + .seconds(2)
            var bytes = [UInt8](repeating: 0, count: 4096)
            while input.count < 16384 && DispatchTime.now() < end {
                try driveCheck(cancelled)
                var readWatch = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&readWatch, 1, 200) > 0 else { continue }
                let count = recv(fd, &bytes, bytes.count, MSG_DONTWAIT)
                if count <= 0 { break }
                input.append(contentsOf: bytes.prefix(count))
                if input.range(of: Data("\r\n\r\n".utf8)) != nil { break }
            }
            guard let value = oauthCallback(input, host: host, state: state) else { continue }
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nReturn to FylSync to check Google sign-in. You can close this tab."
            _ = response.withCString { send(fd, $0, response.utf8.count, MSG_DONTWAIT) }
            if value.isEmpty { throw FylSyncError("Google sign-in was declined.") }
            return value
        }
        throw FylSyncError("Google sign-in timed out. Try connecting again.")
    }
}

func oauthCallback(_ data: Data, host: String, state: String) -> String? {
    guard let text = String(data: data, encoding: .utf8), text.contains("\r\n\r\n") else { return nil }
    let lines = text.components(separatedBy: "\r\n")
    let parts = lines[0].split(separator: " ")
    guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/?"),
          lines.filter({ $0.lowercased().hasPrefix("host:") }).map({ $0.lowercased() }) == ["host: " + host],
          let items = URLComponents(string: String(parts[1]))?.queryItems else { return nil }
    func single(_ key: String) -> String? {
        let matches = items.filter { $0.name == key }
        return matches.count == 1 ? matches[0].value : nil
    }
    guard single("state") == state else { return nil }
    if single("error") != nil { return "" }
    return single("code")
}
