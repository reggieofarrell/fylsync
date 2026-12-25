import Foundation

private final class AccountServer: DriveTransport {
    var id = "studio"
    var status = 200
    var photo = "https://lh3.googleusercontent.com/photo"
    var requests = 0
    var imageRequests = 0
    var finish: () -> Void = {}

    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        try driveCheck(cancelled)
        let url = request.url!
        if url.host == "lh3.googleusercontent.com" {
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil && limit <= 262144)
            imageRequests += 1
            let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
            return DriveResponse(status: 200, body: pixel)
        }
        precondition(url.host == "www.googleapis.com" && url.scheme == "https" && url.path == "/drive/v2/about")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer temporary")
        precondition(request.httpMethod == "GET" && limit == 65536)
        requests += 1
        finish()
        let body = try JSONSerialization.data(withJSONObject: ["permissionId": id,
            "user": ["displayName":"Test", "emailAddress":"studio@example.org", "picture":["url":photo]]])
        return DriveResponse(status: status, body: body)
    }
}

func checkGoogleSignIn() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("client.json")
    let client = #"{"client_id":"test.apps.googleusercontent.com","client_secret":"sample"}"#
    let server = AccountServer()
    var saved: GoogleCredential?
    var writes = 0
    var cancelled = false
    var refresh: String? = "first"
    func connect(_ source: DriveSignIn) throws -> DriveAccount {
        try GoogleDrive.signIn(source, transport: server, cancelled: { cancelled }, load: { saved! },
            login: { config in
                precondition(config.client_id == "test.apps.googleusercontent.com" && config.client_secret == "sample")
                return GoogleTokens(access_token:"temporary", expires_in:3600, refresh_token:refresh, scope:nil, token_type:"Bearer")
            }, save: { saved = $0; writes += 1 })
    }
    func refused<T>(_ message: String, _ work: () throws -> T) {
        let before = writes
        do { _ = try work(); fatalError("Unexpected success") }
        catch {
            precondition(writes == before && error.localizedDescription.contains(message), error.localizedDescription)
            precondition(!error.localizedDescription.contains("provider-detail"))
        }
    }
    for bad in ["{}", "{\"web\":" + client + "}", "{\"installed\":{}}", String(repeating:"x",count:65536)] {
        try Data(bad.utf8).write(to:file)
        refused("Desktop") { try DesktopClientFile.read(file) }
    }
    try Data(("{\"installed\":" + client + "}").utf8).write(to:file)
    let generic = try DesktopClientFile.read(file)
    precondition(generic.projectID == nil && generic.driveAPI.query == nil)
    precondition(PersonalSetup.onboarding.absoluteString == "https://console.cloud.google.com/auth/overview/personal")
    func download(_ project: String, _ id: String = "test.apps.googleusercontent.com", secret: String = "sample") throws {
        let object = ["installed": ["client_id": id, "client_secret": secret, "project_id": project,
                                    "auth_uri": "https://example.invalid", "token_uri": "https://example.invalid"]]
        try JSONSerialization.data(withJSONObject: object).write(to: file)
    }
    let linked = folder.appendingPathComponent("link.json")
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: file)
    for bad in [linked, folder, URL(string:"https://example.invalid/client.json")!] {
        refused("Desktop") { try DesktopClientFile.read(bad) }
    }
    try download("test-cloud", "provider-detail @.apps.googleusercontent.com")
    refused("Desktop") { try DesktopClientFile.read(file) }
    try download("test-cloud", secret: " \n")
    refused("Desktop") { try DesktopClientFile.read(file) }
    for id in ["test-cloud&authuser=5","https://example.invalid","evil\nproject",""] {
        try download(id)
        let untrusted = try DesktopClientFile.read(file)
        precondition(untrusted.projectID == nil && untrusted.driveAPI == generic.driveAPI)
    }
    try download("personal-mode-app-123456")
    let chosen = try DesktopClientFile.read(file)
    precondition(chosen.driveAPI.absoluteString == "https://console.cloud.google.com/apis/library/drive.googleapis.com?project=personal-mode-app-123456")
    let review = PersonalSetup.review(chosen)
    precondition(review.index == 3 && review.previous.index == 2 && review.previous.previous.index == 1)
    precondition(review.previous.previous.previous.index == 0 && writes == 0 && server.requests == 0)
    refresh = nil
    refused("offline") { try connect(.reviewed(chosen.client)) }
    precondition(server.requests == 0)
    refresh = "first"
    // A different file at the same path cannot change a client already reviewed.
    try download("other-project", "other.apps.googleusercontent.com", secret: "different")
    let first = try connect(.reviewed(chosen.client))
    precondition(first.name == "Test" && first.email == "studio@example.org" && first.photo != nil)
    precondition(server.imageRequests == 1 && writes == 1)
    let other = DriveAccount(permissionID: "other", name: "Guest", email: first.email, photo: nil)
    precondition(first.login.title == "studio@example.org" && other.id != first.id && DriveLogin.valid(first.id))
    refused("account is unavailable") { try saved!.checked(for: other.id) }
    let original = try saved!.checked(for: first.id)
    precondition(original.refresh == "first")
    #if FYLSYNC_TEST_KEYCHAIN
    try testKeychain(original, other)
    #endif
    let data = try JSONEncoder().encode(saved!)
    precondition(!String(decoding:data,as:UTF8.self).contains("temporary"))
    saved = try JSONDecoder().decode(GoogleCredential.self,from:data)
    try FileManager.default.removeItem(at:file)
    refresh = "second"
    server.id = "wrong"
    refused("different Google account") { try connect(.reconnect) }
    precondition(server.imageRequests == 1 && saved?.refresh == "first")
    server.id = ""
    refused("verify") { try connect(.reconnect) }
    server.id = "studio"
    server.status = 403
    refused("Drive API") { try connect(.reconnect) }
    refused("Drive API") { try connect(.reviewed(chosen.client)) }
    precondition(saved?.refresh == "first")
    server.status = 200
    server.finish = { cancelled = true }
    refused("Cancelled") { try connect(.reconnect) }
    refused("Cancelled") { try connect(.reviewed(chosen.client)) }
    precondition(saved?.refresh == "first")
    server.finish = {}
    cancelled = false
    for link in ["http://lh3.googleusercontent.com/p", "https://lh3.googleusercontent.com.example.org/p",
                 "https://lh3.googleusercontent.com@evil.example/p", "file:///tmp/image"] {
        server.photo = link
        let result = try connect(.reconnect)
        precondition(result.photo == nil && server.imageRequests == 1 && saved?.refresh == "second")
    }
    let old = "{\"client\":" + client + ",\"refresh\":\"legacy\"}"
    saved = try JSONDecoder().decode(GoogleCredential.self,from:Data(old.utf8))
    precondition(saved?.account == nil)
    _ = try connect(.reconnect)
    precondition(saved?.account?.permissionID == "studio")
    func decode(_ code: Int, _ body:String, refreshing:Bool = true) throws -> GoogleTokens {
        try GoogleTokens.decode(DriveResponse(status:code,body:Data(body.utf8)), refreshing:refreshing)
    }
    refused("created this Personal mode client") { try decode(400,#"{"error":"client_user_mismatch"}"#,refreshing:false) }
    let expired = #"{"error":"invalid_grant","error_description":"provider-detail"}"#
    refused("expired or was revoked") { try decode(400,expired) }
    let message = DriveReconnectRequired().localizedDescription
    precondition(message.contains("Reconnect") && !message.localizedCaseInsensitiveContains("testing mode")
                 && !message.localizedCaseInsensitiveContains("seven days"))
    refused("sign-in code") { try decode(400,expired,refreshing:false) }
    refused("desktop client") { try decode(401,#"{"error":"invalid_client"}"#) }
    refused("temporarily") { try decode(503,"provider-detail") }
    refused("failed") { try decode(200,"provider-detail") }
    let prefix = #"{"access_token":"short","expires_in":3600,"token_type":"Bearer""#
    refused("requested Drive access") { try decode(200,prefix + #","scope":"https://www.googleapis.com/auth/drive.file"}"#) }
    _ = try decode(200,prefix + "}")
    _ = try decode(200,prefix + #","scope":"https://www.googleapis.com/auth/drive"}"#)
    print("PASS – Google setup, profile, token errors, migration, reconnect, cancellation and account protection")
}
