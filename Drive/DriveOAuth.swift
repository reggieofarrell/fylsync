import AppKit
import CryptoKit
import Darwin
import Foundation
import Security
import LocalAuthentication
import ImageIO

private let driveScope = "https://www.googleapis.com/auth/drive"

struct GoogleClient: Codable {
    let client_id: String
    let client_secret: String
}

enum DriveSignIn {
    case reviewed(GoogleClient)
    case reconnect
}

struct DriveReconnectRequired: LocalizedError {
    var errorDescription: String? {
        "Google access expired or was revoked. Open Google Drive in the sidebar and choose Reconnect."
    }
}

struct DriveAccount: Codable {
    let permissionID: String
    let name: String?
    let email: String?
    let photo: Data?

    static func fetch(_ access: String, expectedID: String?, transport: DriveTransport,
                      cancelled: Cancelled) throws -> Self {
        struct Picture: Decodable { let url: String? }
        struct User: Decodable { let displayName: String?; let emailAddress: String?; let picture: Picture? }
        struct About: Decodable { let permissionId: String; let user: User? }
        let url = URL(string: "https://www.googleapis.com/drive/v2/about?fields=permissionId,user(displayName,emailAddress,picture(url))")!
        var request = URLRequest(url: url)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let result = try transport.send(request, limit: 65536, cancelled: cancelled)
        if result.status == 403 {
            throw FylSyncError("Google refused Drive access. Check that the Drive API is enabled for this project and your account has access. If you just enabled it, wait a moment and try again.")
        }
        let body = try result.checked()
        guard let about = try? JSONDecoder().decode(About.self, from: body), validDriveID(about.permissionId) else {
            throw FylSyncError("Couldn’t verify the Google Drive account. Try signing in again.")
        }
        if let expectedID, expectedID != about.permissionId {
            throw FylSyncError("You chose a different Google account. Reconnect with the original account or choose Add Account for another sign-in.")
        }
        let photo = try? thumbnail(about.user?.picture?.url, transport: transport, cancelled: cancelled)
        return Self(permissionID: about.permissionId, name: about.user?.displayName,
                    email: about.user?.emailAddress, photo: photo)
    }

    // Best effort. Never attach a bearer token or follow an arbitrary profile URL.
    private static func thumbnail(_ link: String?, transport: DriveTransport, cancelled: Cancelled) throws -> Data? {
        guard let link, let url = URL(string: link), url.scheme == "https",
              url.host == "lh3.googleusercontent.com", url.user == nil, url.password == nil,
              url.port == nil, !cancelled() else { return nil }
        let result = try transport.send(URLRequest(url: url, timeoutInterval: 5), limit: 256 * 1024, cancelled: cancelled)
        guard result.status == 200, let source = CGImageSourceCreateWithData(result.body as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 80
              ] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}

// This is a local, non-synchronizing Keychain item. No tokens go into jobs,
// preferences, log messages or the project folder.
struct GoogleCredential: Codable {
    let client: GoogleClient
    let refresh: String
    let account: DriveAccount? // Absent in credentials saved before 0.7.

    #if FYLSYNC_TEST_KEYCHAIN
    static let service = "FylSync-Isolated-Test-" + UUID().uuidString
    #else
    private static let service = "FylSync.GoogleDrive.OAuth"
    #endif
    private static let legacy = "desktop"

    private static func query(_ key: String? = nil) -> [String:Any] {
        var request: [String:Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false
        ]
        if let key { request[kSecAttrAccount as String] = key }
        return request
    }

    // Enumerate only labels and stable identifiers. Never read every refresh token.
    static func inventory() throws -> ([DriveLogin], Bool) {
        var request = query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return ([],false) }
        guard status == errSecSuccess, let entries = result as? [[String:Any]] else {
            throw FylSyncError("Cannot list Google accounts. Unlock Keychain and try again.")
        }
        var accounts = [DriveLogin]()
        var legacyFound = false
        for entry in entries {
            guard let key = entry[kSecAttrAccount as String] as? String else { continue }
            if key == legacy { legacyFound = true; continue }
            guard DriveLogin.valid(key) else { continue }
            let email = entry[kSecAttrDescription as String] as? String
            accounts.append(DriveLogin(id: key, email: email))
        }
        if legacyFound, let old = try? read(legacy, interactive: false), let profile = old.account {
            if !accounts.contains(where: { $0.id == profile.id }) { accounts.append(profile.login) }
            legacyFound = false
        }
        return (accounts.sorted { $0.title < $1.title },legacyFound)
    }

    private static func read(_ key: String, interactive: Bool = true) throws -> GoogleCredential {
        var request = query(key)
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            request[kSecUseAuthenticationContext as String] = context
        }
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let cred = try? JSONDecoder().decode(Self.self, from: data) else {
            throw FylSyncError("Reconnect this Google account or allow access to its Keychain item.")
        }
        return cred
    }

    static func previous() throws -> GoogleCredential { try read(legacy) }

    private static func slot(_ id: String) throws -> String {
        guard DriveLogin.valid(id) else { throw DriveLogin.unavailable }
        let status = SecItemCopyMatching(query(id) as CFDictionary, nil)
        if status == errSecSuccess { return id }
        if status == errSecItemNotFound && SecItemCopyMatching(query(legacy) as CFDictionary, nil) == errSecSuccess {
            return legacy
        }
        throw DriveLogin.unavailable
    }

    func checked(for id: String) throws -> Self {
        guard account?.id == id else { throw DriveLogin.unavailable }
        return self
    }

    static func load(_ id: String, interactive: Bool = true) throws -> Self {
        try read(slot(id), interactive: interactive).checked(for: id)
    }

    static func remove(_ id: String) throws {
        let key = try slot(id)
        _ = try read(key).checked(for: id)
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FylSyncError("Could not remove the selected Drive account from Keychain.")
        }
    }

    func save(replacingLegacy: Bool = false) throws {
        guard let profile = account else { throw DriveLogin.unavailable }
        let id = profile.id
        var values: [String:Any] = [kSecValueData as String: try JSONEncoder().encode(self),
                                    kSecAttrLabel as String: "FylSync – Google Drive · " + profile.login.title,
                                    kSecAttrDescription as String: profile.email ?? ""]
        let old = replacingLegacy || (try? Self.read(Self.legacy, interactive: false).account?.id) == id
        if old {
            values[kSecAttrAccount as String] = id
            let status = SecItemUpdate(Self.query(Self.legacy) as CFDictionary, values as CFDictionary)
            guard status == errSecSuccess else { throw FylSyncError("Couldn’t upgrade the original Keychain item. The previous connection is unchanged.") }
            return
        }
        let key = Self.query(id)
        var status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = key.merging(values) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw FylSyncError("Could not save authorization in Keychain.") }
    }
}

extension DriveAccount {
    var id: String { sha256(Data(permissionID.utf8)) }
    var login: DriveLogin { DriveLogin(id: id, email: email) }
}

extension GoogleDrive {
    static func connect(_ source: DriveSignIn, accountID: String?, cancelled: Cancelled) throws -> DriveAccount {
        var legacy = false
        return try signIn(source, transport: DriveHTTP(), cancelled: cancelled,
                   load: {
                       if let accountID { return try GoogleCredential.load(accountID) }
                       legacy = true
                       return try GoogleCredential.previous()
                   },
                   login: { try authorize($0, offline: true, cancelled: cancelled) },
                   save: { try $0.save(replacingLegacy: legacy) })
    }

    // Replace the saved connection only after validating the complete new grant.
    static func signIn(_ source: DriveSignIn, transport: DriveTransport, cancelled: Cancelled,
                       load: () throws -> GoogleCredential, login: (GoogleClient) throws -> GoogleTokens,
                       save: (GoogleCredential) throws -> Void) throws -> DriveAccount {
        try driveCheck(cancelled)
        let client: GoogleClient
        let expectedID: String?
        switch source {
        case .reviewed(let selected):
            client = selected
            expectedID = nil
        case .reconnect:
            let saved = try load()
            client = saved.client
            expectedID = saved.account?.permissionID
        }
        let tokens = try login(client)
        guard let refresh = tokens.refresh_token, !refresh.isEmpty else {
            throw FylSyncError("Google did not grant offline access. Reconnect and allow Drive access.")
        }
        try driveCheck(cancelled)
        let account = try DriveAccount.fetch(tokens.access_token, expectedID: expectedID,
                                             transport: transport, cancelled: cancelled)
        try driveCheck(cancelled)
        try save(GoogleCredential(client: client, refresh: refresh, account: account))
        return account
    }

    // Only from the explicit second-account option in the transfer test.
    // Reuse the desktop client, never replace the primary account in Keychain.
    func diagnosticPeer(folder: String, accountID: String, cancelled: @escaping Cancelled) throws -> GoogleDrive {
        try driveCheck(cancelled)
        let client = try GoogleCredential.load(accountID).client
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

struct GoogleTokens: Decodable {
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
        return try decode(result, refreshing: params["grant_type"] == "refresh_token")
    }

    static func decode(_ result: DriveResponse, refreshing: Bool) throws -> Self {
        struct Failure: Decodable { let error: String }
        if result.status == 400 || result.status == 401 {
            switch (try? JSONDecoder().decode(Failure.self, from: result.body))?.error {
            case "client_user_mismatch":
                throw FylSyncError("Sign in with the Google account that created this Personal mode client, or set up a client with your own account.")
            case "invalid_grant" where refreshing: throw DriveReconnectRequired()
            case "invalid_grant": throw FylSyncError("The sign-in code expired or was already used. Start sign-in again.")
            case "invalid_client", "unauthorized_client", "deleted_client":
                throw FylSyncError("Google rejected this desktop client. Check the Cloud project. To change clients, disconnect and choose a new Desktop app JSON.")
            default: break
            }
        }
        if result.status == 429 || result.status >= 500 {
            throw FylSyncError("Google sign-in is temporarily unavailable. Try again later.")
        }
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

func driveTokenProvider(accountID: String, cancelled: @escaping Cancelled) throws -> () throws -> String {
    let credential = try GoogleCredential.load(accountID)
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
