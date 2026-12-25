import Foundation

// Synthetic bytes only. No sign-in, Keychain, user preferences or network.
final class FixtureDrive: DriveTransport {
    struct Item {
        let id: String
        var parent: String
        var title: String
        var bytes: Data?
        var version = 1
        var trashed = false
        var tag: String { "\"revision-\(version)\"" }
    }

    var items = [
        "shared": Item(id: "shared", parent: "home", title: "project", bytes: nil),
        "als": Item(id: "als", parent: "shared", title: "Set.als", bytes: Data([1, 2, 3]))
    ]
    var beforeListing: (() throws -> Void)?
    var race = false, noTag = false, noChecksum = false, forbidTrash = false
    var partial = false, corrupt = false, invalidMedia = false, raceCreate = false
    var writes = 0, calls = 0, next = 0
    var pageTwo = false, targeted = false
    var loseNextWrite = false
    var omitted = Set<String>()
    var denied: [String: Int] = [:]
    var mediaRequests = 0
    var ignoreStale: String?
    var staleStatus = 412
    var staleAttempts: [String] = []
    var putIDs: [String] = []
    var isSharedRoot = false
    var rootIsShortcut = false
    var inaccessible = Set<String>()
    var native = Set<String>()

    private func object(_ item: Item) -> [String: Any] {
        var result: [String: Any] = [
            "id": item.id, "title": item.title, "version": String(item.version),
            "parents": [["id": item.parent]], "labels": ["trashed": item.trashed],
            "mimeType": item.bytes == nil ? "application/vnd.google-apps.folder" : "audio/wav",
            "capabilities": ["canTrash": !forbidTrash, "canAddChildren": true, "canListChildren": !inaccessible.contains(item.id),
                             "canDownload": !inaccessible.contains(item.id), "canModifyContent": true, "canRename": true,
                             "canMoveItemWithinDrive": true, "canMoveChildrenWithinDrive": true]
        ]
        if native.contains(item.id) { result["mimeType"] = "application/vnd.google-apps.document" }
        if isSharedRoot && item.id == "shared" { result["driveId"] = "shared" }
        if rootIsShortcut && item.id == "shared" { result["mimeType"] = "application/vnd.google-apps.shortcut" }
        if !noTag { result["etag"] = item.tag }
        if let bytes = item.bytes {
            if !noChecksum { result["sha256Checksum"] = sha256(bytes) }
            result["fileSize"] = String(bytes.count)
        }
        return result
    }

    func send(_ r: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        calls += 1
        let url = r.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func field(_ name: String) -> String? { query.first { $0.name == name }?.value }
        func json(_ value: Any) throws -> DriveResponse {
            DriveResponse(status: 200, body: try JSONSerialization.data(withJSONObject: value))
        }
        precondition(url.host == "www.googleapis.com" && url.scheme == "https")
        let bearer = r.value(forHTTPHeaderField: "Authorization")!
        precondition(["Bearer fixture", "Bearer collaborator"].contains(bearer))
        let id = url.lastPathComponent
        if id == "about" { return try json(["permissionId": String(bearer.dropFirst(7)), "rootFolderId": "home"]) }
        if id == "generateIds" {
            next += 1
            return try json(["ids": ["allocated\(next)"]])
        }
        precondition(r.value(forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") == "shared/key1")
        precondition(field("supportsAllDrives") == "true")
        if r.httpMethod == "GET" {
            if id == "files" {
                try beforeListing?()
                let parent = field("q")!.split(separator: "'")[0]
                if field("pageToken") == nil {
                    return try json(["items": [], "nextPageToken": "abc+123"])
                }
                precondition(field("pageToken") == "abc+123")
                pageTwo = true
                let excludeTrash = field("q")!.contains("trashed = false")
                var files = items.values.filter { $0.parent == parent && !(excludeTrash && $0.trashed) && !omitted.contains($0.id) }
                if let range = field("q")!.range(of: " and title = '") {
                    targeted = true
                    let title = String(field("q")![range.upperBound...].dropLast()).replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\\\\", with: "\\")
                    files = files.filter { $0.title.lowercased() == title.lowercased() }
                }
                return try json(["items": files.map(object), "incompleteSearch": partial])
            }
            if let status = denied[id] { return DriveResponse(status: status, body: Data()) }
            guard let item = items[id] else { return DriveResponse(status: 404, body: Data()) }
            if field("alt") == "media" {
                mediaRequests += 1
                precondition(limit == item.bytes?.count)
                return DriveResponse(status: 200, body: invalidMedia ? Data([9, 9, 9]) : item.bytes!)
            }
            return try json(object(item))
        }
        writes += 1
        if r.httpMethod == "PUT" {
            var item = items[id]!
            putIDs.append(id)
            let tag = r.value(forHTTPHeaderField: "If-Match")
            let route = field("uploadType") == "media" ? "update" : "trash"
            if tag != item.tag {
                precondition(tag == "\"revision-1\"" && item.version == 2 && item.title.hasPrefix("FylSync check "))
                staleAttempts.append(route)
                if ignoreStale != route { return DriveResponse(status: staleStatus, body: Data()) }
            }
            if race { return DriveResponse(status: 412, body: Data()) }
            if field("uploadType") == nil,
               let body = try JSONSerialization.jsonObject(with:r.httpBody!) as? [String:String] {
                if let title = body["title"] { item.title = title }
                if let target = field("addParents") {
                    precondition(field("removeParents") == item.parent)
                    item.parent = target
                }
            } else if field("uploadType") == "media" {
                precondition(url.path.hasPrefix("/upload/") && field("newRevision") == "true")
                item.bytes = corrupt ? Data([8]) : r.httpBody!
            } else {
                let body = try JSONSerialization.jsonObject(with: r.httpBody!) as! [String: [String: Bool]]
                precondition(body["labels"]?["trashed"] == true)
                item.trashed = true
            }
            item.version += 1
            items[id] = item
            if loseNextWrite {
                loseNextWrite = false
                throw FylSyncError("Mock response lost after commit")
            }
            return try json(object(item))
        }
        precondition(r.httpMethod == "POST" && id == "files")
        var body = r.httpBody!
        var bytes: Data?
        if field("uploadType") == "multipart" {
            let boundary = r.value(forHTTPHeaderField: "Content-Type")!.components(separatedBy: "boundary=")[1]
            let first = body.range(of: Data("\r\n\r\n".utf8))!.upperBound
            let second = body.range(of: Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))!
            let last = body.range(of: Data("\r\n--\(boundary)--\r\n".utf8))!.lowerBound
            bytes = Data(body[second.upperBound..<last])
            body = Data(body[first..<second.lowerBound])
        }
        let meta = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        let added = Item(id: meta["id"] as! String, parent: (meta["parents"] as! [[String: String]])[0]["id"]!,
                         title: meta["title"] as! String, bytes: bytes)
        items[added.id] = added
        if raceCreate {
            items["racing"] = Item(id: "racing", parent: added.parent, title: added.title, bytes: Data([99]))
        }
        return try json(object(added))
    }
}

#if !DRIVE_ROUND_TRIP
@main struct DriveTests {
    static func main() throws {
        try checkGoogleSignIn()
        func expectFailure<T>(_ work: () throws -> T) {
            do { _ = try work(); fatalError("Expected operation to stop") }
            catch is FylSyncError { }
            catch { fatalError("Unexpected error \(error)") }
        }
        let folder = "https://drive.google.com/drive/u/0/folders/shared?resourcekey=key1"
        let parsed = try GoogleDrive.folderID(from: folder)
        precondition(parsed == "shared")
        for invalid in ["", "root", "../foo", "https://example.org/folders/test", "https://drive.google.com/file/d/id/view"] {
            expectFailure { try GoogleDrive.folderID(from: invalid) }
        }
        func callback(_ query: String) -> String? {
            oauthCallback(Data("GET /?\(query) HTTP/1.1\r\nHost: 127.0.0.1:123\r\n\r\n".utf8),
                          host: "127.0.0.1:123", state: "ours")
        }
        precondition(callback("code=abc%2F123&state=ours") == "abc/123")
        precondition(callback("code=abc&state=other") == nil)
        precondition(callback("code=abc&state=ours&state=other") == nil)
        precondition(callback("error=denied&state=ours") == "")
        func freshDiagnostic() throws -> (FixtureDrive, GoogleDrive) {
            let server = FixtureDrive()
            server.items["als"] = nil
            return (server, try GoogleDrive(folder: folder, transport: server, access: { "fixture" }))
        }
        func refusedProbe(_ server: FixtureDrive, _ probe: GoogleDrive, writes: Int, message: String,
                          hook: @escaping Report = { _, _, _ in }) {
            do { try probe.runDiagnostic(progress: hook); fatalError("Unsafe probe passed") }
            catch {
                precondition(error.localizedDescription.contains(message), error.localizedDescription)
                if writes > 0 { precondition(error.localizedDescription.contains("may remain")) }
                precondition(server.writes == writes)
                precondition(server.putIDs.allSatisfy { $0 == "allocated1" })
            }
        }
        for title in ["occupied.als", ".DS_Store", ".hidden", "Empty folder"] {
            let (server, probe) = try freshDiagnostic()
            server.items["existing"] = .init(id: "existing", parent: "shared", title: title,
                                              bytes: title == "Empty folder" ? nil : Data())
            refusedProbe(server, probe, writes: 0, message: "completely empty")
            precondition(server.next == 0)
        }
        do {
            let (server, probe) = try freshDiagnostic()
            server.isSharedRoot = true
            refusedProbe(server, probe, writes: 0, message: "project folder")
            server.isSharedRoot = false
            server.rootIsShortcut = true
            refusedProbe(server, probe, writes: 0, message: "shortcut")
            server.rootIsShortcut = false
            refusedProbe(server, probe, writes: 0, message: "completely empty") { _, step, _ in
                if step == 1 { server.items["race"] = .init(id: "race", parent: "shared", title: "Other", bytes: Data()) }
            }
        }
        for route in ["update", "trash"] {
            let (server, probe) = try freshDiagnostic()
            server.ignoreStale = route
            refusedProbe(server, probe, writes: route == "update" ? 3 : 4, message: "Expected HTTP 412")
            precondition(server.items["allocated1"]!.trashed == (route == "trash"))
        }
        do {
            let (server, probe) = try freshDiagnostic()
            server.staleStatus = 403
            refusedProbe(server, probe, writes: 3, message: "HTTP 403")
            precondition(server.items["allocated1"]!.trashed == false)
        }
        do {
            let (server, probe) = try freshDiagnostic()
            refusedProbe(server, probe, writes: 4, message: "may remain") { _, step, _ in
                if step == 5 {
                    server.items["allocated1"]!.version += 1
                    server.items["allocated1"]!.bytes = Data([99])
                }
            }
            precondition(server.items["allocated1"]!.bytes == Data([99]) && !server.items["allocated1"]!.trashed)
        }
        do {
            let (server, probe) = try freshDiagnostic()
            var progress: [Int] = []
            try probe.runDiagnostic { _, step, total in
                precondition(total == 6)
                progress.append(step)
            }
            precondition(progress == Array(0...6))
            precondition(server.writes == 5 && server.staleAttempts == ["update", "trash"])
            precondition(server.putIDs == Array(repeating: "allocated1", count: 4))
            precondition(server.items.count == 2 && server.items["allocated1"]!.trashed)
            precondition(server.items["allocated1"]!.version == 3 && server.mediaRequests >= 2)
        }
        let fake = FixtureDrive()
        var cancelled = false
        let drive = try GoogleDrive(folder: folder, transport: fake, access: { "fixture" }, cancelled: { cancelled })
        let original = try drive.scan()["Set.als"]!
        precondition(fake.pageTwo && original.size == 3 && original.digest == sha256(Data([1, 2, 3])))
        let before = fake.items
        try drive.requireCurrent("Set.als", expected: original)
        fake.noChecksum = true
        try drive.requireCurrent("Set.als", expected: original)
        fake.noChecksum = false
        fake.items["als"]!.bytes = Data([9, 9, 9])
        expectFailure { try drive.requireCurrent("Set.als", expected: original) }
        fake.items = before
        fake.items["als"]!.version += 1
        expectFailure { try drive.requireCurrent("Set.als", expected: original) }
        fake.items = before
        func verify(_ snapshot: [String: Stamp]) throws {
            try drive.verifyDisappearance(of: "Set.als", previousToken: original.token,
                                          previousDigest: original.digest, current: snapshot)
        }
        fake.omitted = ["als"]
        let missing = try drive.scan()
        precondition(missing.isEmpty)
        expectFailure { try verify(missing) } // Listing omitted a live, readable item.
        for code in [403, 404] {
            fake.denied["als"] = code
            expectFailure { try verify(missing) }
        }
        fake.omitted = []
        fake.denied = [:]
        fake.items["als"]!.parent = "other-project"
        fake.items["als"]!.version += 1
        expectFailure { try verify(drive.scan()) }
        fake.items["als"]!.trashed = true
        fake.noChecksum = true
        expectFailure { try verify(drive.scan()) }
        fake.noChecksum = false
        fake.items["als"]!.bytes = Data([9])
        expectFailure { try verify(drive.scan()) }
        fake.items["als"] = before["als"]
        fake.items["als"]!.trashed = true
        fake.items["als"]!.version += 1
        let inTrash = try drive.scan()
        try verify(inTrash)
        fake.items["replacement"] = .init(id: "replacement", parent: "shared", title: "Set.als", bytes: Data([9]))
        expectFailure { try verify(inTrash) }
        fake.items = before
        fake.items["moved"] = .init(id: "moved", parent: "shared", title: "Moved", bytes: nil)
        fake.items["als"]!.parent = "moved"
        fake.items["als"]!.version += 1
        let moved = try drive.scan()
        try verify(moved)
        fake.items["moved"]!.parent = "other-project"
        expectFailure { try verify(moved) }
        fake.items["moved"]!.parent = "shared"
        fake.items["als"]!.bytes = Data([2])
        expectFailure { try verify(drive.scan()) }
        precondition(fake.mediaRequests == 0 && fake.writes == 0)
        fake.items = before
        fake.noChecksum = true
        let fallback = try drive.scan()
        precondition(fallback["Set.als"] == original)
        fake.noChecksum = false
        fake.invalidMedia = true
        expectFailure { try drive.read("Set.als", expected: original) }
        fake.invalidMedia = false
        fake.partial = true
        expectFailure { try drive.scan() }
        fake.partial = false
        for name in ["Set.als", "SET.als", "foo/bar", "foo/\u{301}bar", ".fylsync-tmp-a", "..", "bad\nname"] {
            fake.items["extra"] = FixtureDrive.Item(id: "extra", parent: "shared", title: name, bytes: nil)
            expectFailure { try drive.scan() }
            if name.lowercased() == "set.als" { expectFailure { try drive.remove("Set.als", expected: original) } }
        }
        fake.items["extra"] = nil
        expectFailure { try drive.write(Data(), to: "Set.als", expected: nil) }
        fake.items["als"]!.version += 1
        expectFailure { try drive.write(Data(), to: "Set.als", expected: original) }
        expectFailure { try drive.remove("Set.als", expected: original) }
        fake.items["als"]!.version -= 1
        fake.noTag = true
        expectFailure { try drive.write(Data(), to: "Set.als", expected: original) }
        fake.noTag = false
        fake.forbidTrash = true
        expectFailure { try drive.remove("Set.als", expected: original) }
        fake.forbidTrash = false
        precondition(fake.writes == 0)
        fake.race = true
        expectFailure { try drive.write(Data(), to: "Set.als", expected: original) }
        expectFailure { try drive.remove("Set.als", expected: original) }
        precondition(fake.writes == 2 && fake.items["als"]!.version == 1)
        fake.race = false
        let binary = Data((0...255).map { UInt8($0) })
        let revised = try drive.write(binary, to: "Set.als", expected: original)
        let contents = try drive.read("Set.als", expected: revised)
        precondition(contents == binary && original.token != revised.token)
        try drive.remove("Set.als", expected: revised)
        precondition(fake.items["als"]!.trashed)
        expectFailure { try drive.remove("Set.als", expected: revised) }
        let path = "Samples/DJ's Hi-Hat + 対.wav"
        let created = try drive.write(binary, to: path, expected: nil)
        let synced = try drive.scan()
        precondition(fake.targeted && synced == [path: created] && created.digest == sha256(binary))
        fake.corrupt = true
        expectFailure { try drive.write(binary, to: path, expected: created) }
        fake.raceCreate = true
        expectFailure { try drive.write(binary, to: "bass.wav", expected: nil) }
        precondition(fake.items["racing"]!.bytes == Data([99]))
        let calls = fake.calls
        cancelled = true
        expectFailure { try drive.scan() }
        precondition(fake.calls == calls)
        print("Drive mock tests passed — readiness diagnostic, OAuth callback, pagination, validation, hashes, visibility loss, move and Trash evidence, staged sources, conditional edits, creation races and cancellation")
    }
}
#endif
