// SPDX-License-Identifier: GPL-3.0-only
// This harness never initializes OAuth, Keychain or URLSession. The "live"
// diagnostic itself is invoked against a stateful, injected Drive simulator.
import Foundation

#if !FYLSYNC_TESTS
#error("Run Tests/Live/check.sh with a disposable test home.")
#endif

private func ensure(_ value: @autoclosure () throws -> Bool, _ why: String) throws {
    if try !value() { throw FylSyncError("Test failed: " + why) }
}
private func refuse(_ text: String = "", _ work: () throws -> Void) throws {
    do { try work() }
    catch let error as FylSyncError where text.isEmpty || error.message.contains(text) { return }
    throw FylSyncError("Test failed: did not stop for " + text)
}

private final class Mock: DriveTransport {
    struct Item {
        let id: String
        var name: String
        var parent = "rootID"
        var data: Data?
        var version = 1
        var trash = false
        var tag: String { "\"tag-\(id)-\(version)\"" }
    }
    struct Upload {
        var item: Item
        let tag: String?
        let total: Int
        var bytes = Data()
    }
    var items: [String: Item] = ["rootID": Item(id: "rootID", name: "Test", parent: "myDrive")]
    var upload: Upload?
    var mutationIDs = [String]()
    var blocked = Set<String>()
    var listed = Set<String>()
    var media = 0, allocations = 0, probes = 0, rejected = 0, moved = 0
    var ignoreStale = false, fakeSuccess = false, staleMove = false, omitChecksum = false
    var corruptDownload = false, wrongRange = false, unexpectedItem = false
    var indexAfterUpload = false, replaceRevision = false
    var indexAfterReadback = false, pendingIndex = false
    var editor = ""
    var ranges = [String]()

    func drive(_ account: String = "owner", folder: String = "rootID") throws -> GoogleDrive {
        try GoogleDrive(folder: folder, transport: self, access: { account })
    }

    private func meta(_ item: Item) -> [String: Any] {
        let permissions = ["canDownload", "canListChildren", "canTrash", "canModifyContent",
                           "canAddChildren", "canRename", "canMoveItemWithinDrive", "canMoveChildrenWithinDrive"]
        var out: [String: Any] = [
            "id": item.id, "title": item.name, "version": String(item.version), "etag": item.tag,
            "parents": [["id": item.parent]], "labels": ["trashed": item.trash],
            "mimeType": item.data == nil ? "application/vnd.google-apps.folder" : "application/octet-stream",
            "capabilities": Dictionary(uniqueKeysWithValues: permissions.map { ($0, !blocked.contains($0)) })
        ]
        if let data = item.data {
            out["headRevisionId"] = replaceRevision && item.version > 1 ? "different" : "content-1"
            out["fileSize"] = String(data.count)
            if !omitChecksum { out["sha256Checksum"] = sha256(data) }
        }
        return out
    }

    func send(_ req: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        func json(_ object: Any) throws -> DriveResponse {
            DriveResponse(status: 200, body: try JSONSerialization.data(withJSONObject: object))
        }
        let url = req.url!
        let id = url.lastPathComponent
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ key: String) -> String? { fields.first { $0.name == key }?.value }
        let user = req.value(forHTTPHeaderField: "Authorization")!
        let tag = req.value(forHTTPHeaderField: "If-Match")
        let body = req.httpBody ?? Data()
        precondition(url.host == "www.googleapis.com" && url.scheme == "https")
        if req.httpMethod == "GET" {
            if id == "about" { return try json(["permissionId": String(user.dropFirst(7)), "rootFolderId": "myDrive"]) }
            if id == "generateIds" {
                allocations += 1
                return try json(["ids": ["created\(allocations)"]])
            }
            if id == "files" {
                let query = q("q")!
                let folder = String(query.split(separator: "'")[0])
                listed.insert(folder)
                var found = items.values.filter { $0.parent == folder && (!query.contains("trashed = false") || !$0.trash) }
                if let marker = query.range(of: " and title = '") {
                    let name = query[marker.upperBound...].dropLast()
                    found = found.filter { $0.name.lowercased() == name.lowercased() }
                }
                return try json(["items": found.map(meta), "incompleteSearch": false])
            }
            guard let item = items[id] else { return DriveResponse(status: 404, body: Data()) }
            if q("alt") != "media" {
                if pendingIndex && item.data != nil {
                    pendingIndex = false
                    items[id]!.version += 1
                }
                return try json(meta(item))
            }
            media += 1
            let data = item.data!
            if let span = req.value(forHTTPHeaderField: "Range") {
                precondition(tag == nil)
                ranges.append(span)
                let pair = span.dropFirst(6).split(separator: "-").map { Int($0)! }
                var part = Data(data[pair[0]...pair[1]])
                if corruptDownload { part[0] ^= 1 }
                return DriveResponse(status: 206, body: part,
                                     contentRange: "bytes \(pair[0])-\(pair[1])/\(data.count)")
            }
            return DriveResponse(status: 200, body: data)
        }

        if q("uploadType") == "resumable" {
            if q("upload_id") == nil {
                let target: Item
                if req.httpMethod == "POST" {
                    let dict = try JSONSerialization.jsonObject(with: body) as! [String: Any]
                    let parent = (dict["parents"] as! [[String: String]])[0]["id"]!
                    target = Item(id: dict["id"] as! String, name: dict["title"] as! String, parent: parent)
                    precondition(target.id == "created1" && parent == "rootID" && items[target.id] == nil)
                } else {
                    target = items[id]!
                    precondition(req.httpMethod == "PUT" && tag == target.tag)
                }
                upload = Upload(item: target, tag: tag, total: Int(req.value(forHTTPHeaderField: "X-Upload-Content-Length")!)!)
                mutationIDs.append(target.id)
                return DriveResponse(status: 200, body: Data(),
                                     location: "https://www.googleapis.com\(url.path)?uploadType=resumable&upload_id=probe")
            }
            var pending = upload!
            precondition(req.httpMethod == "PUT" && pending.tag == tag)
            let range = req.value(forHTTPHeaderField: "Content-Range")!
            if body.isEmpty {
                probes += 1
                precondition(range == "bytes */\(pending.total)")
                return DriveResponse(status: 308, body: Data(),
                                     range: wrongRange ? "bytes=0-12" : "bytes=0-\(pending.bytes.count - 1)")
            }
            precondition(range == "bytes \(pending.bytes.count)-\(pending.bytes.count + body.count - 1)/\(pending.total)")
            if let tag, tag != items[id]!.tag {
                rejected += 1
                if !ignoreStale { return DriveResponse(status: 412, body: Data()) }
            }
            pending.bytes.append(body)
            if pending.bytes.count < pending.total {
                upload = pending
                return DriveResponse(status: 308, body: Data(), range: "bytes=0-\(pending.bytes.count - 1)")
            }
            var item = pending.item
            if pending.tag != nil { item.version += 1 }
            item.data = pending.bytes
            items[item.id] = item
            upload = nil
            if indexAfterUpload { items[item.id]!.version += 1 }
            return try json(meta(item))
        }

        if req.httpMethod == "POST" {
            let values = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            let parent = (values["parents"] as! [[String: String]])[0]["id"]!
            let entry = Item(id: values["id"] as! String, name: values["title"] as! String, parent: parent)
            items[entry.id] = entry
            mutationIDs.append(entry.id)
            return try json(meta(entry))
        }
        precondition(req.httpMethod == "PUT")
        var item = items[id]!
        precondition(tag == item.tag)
        mutationIDs.append(id)
        if q("uploadType") == "media" {
            editor = user
            pendingIndex = indexAfterReadback
            item.data = body
        } else {
            let values = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            if let labels = values["labels"] as? [String: Bool] {
                precondition(labels["trashed"] == true)
                item.trash = true
            } else {
                if staleMove { return DriveResponse(status: 412, body: Data()) }
                precondition(!url.path.hasPrefix("/upload/") && body.count < 512)
                if let title = values["title"] as? String { item.name = title }
                if let target = q("addParents") {
                    precondition(q("removeParents") == item.parent)
                    item.parent = target
                }
                moved += 1
                if unexpectedItem { items["intruder"] = Item(id: "intruder", name: item.name, parent: item.parent, data: Data([99])) }
            }
        }
        item.version += 1
        if !fakeSuccess { items[id] = item }
        return try json(meta(item))
    }
}

@main enum ProbeTests {
    static func main() {
        do {
            try moves()
            try counters()
            try diagnostics()
            print("Drive metadata moves, transfer counters, filtering, interrupted upload/download, competing edits and safety refusals passed against the simulated API.")
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func counters() throws {
        let cache = SyncService.home
        try makePrivate(cache)
        let service = Mock()
        var pause = false
        var events = [[Int64]]()
        let endpoint = try GoogleDrive(folder: "rootID", transport: service, access: { "owner" }, cancelled: { pause })
        func staged(_ data: Data, _ name: String) throws -> StagedFile {
            let source = cache.appendingPathComponent(name)
            try persist(data, source)
            let stamp = Stamp(digest: sha256(data), size: Int64(data.count), token: name)
            return try StagedFile(source, stamp: stamp, cancelled: { false })
        }
        let n = Int64(transferBlock)
        endpoint.onBlock = { offset, delta in
            events.append([offset, delta])
            if offset == n && delta > 0 { pause = true }
        }
        let large = try staged(Data(repeating: 2, count: transferBlock + 773), "large")
        let small = try staged(Data([3, 4, 5]), "small")
        let path = "Test.bin"
        try refuse("Cancelled") { _ = try endpoint.install(large, to: path, expected: nil, cache: cache, recheck: {}) }
        pause = false
        let received = try endpoint.install(large, to: path, expected: nil, cache: cache, recheck: {})
        let expected: [[Int64]] = [[n, n], [n, 0], [n + 773, 773]]
        try ensure(events == expected, "upload checkpoint must not double-count accepted bytes")
        events.removeAll()
        let target = cache.appendingPathComponent("download")
        try refuse("Cancelled") { try endpoint.capture(path, expected: received, stage: target, cache: cache) }
        pause = false
        try endpoint.capture(path, expected: received, stage: target, cache: cache)
        try ensure(events == expected, "download checkpoint must not double-count accepted bytes")
        events.removeAll()
        let tiny = try endpoint.install(small, to: path, expected: received, cache: cache, recheck: {})
        try endpoint.capture(path, expected: tiny, stage: cache.appendingPathComponent("tiny"), cache: cache)
        try ensure(events == [[3, 3], [3, 3]], "small files must report exactly one accepted block per direction")
    }

    static func moves() throws {
        let service = Mock()
        service.items["one"] = .init(id: "one", name: "A.als", data: Data([1,2,3]))
        service.items["folder"] = .init(id:"folder", name: "Samples")
        service.items["skip"] = .init(id: "skip", name: "Skip", data: Data([7]))
        let endpoint = try service.drive()
        var events = [(Int64, Int64)]()
        endpoint.onBlock = { events.append(($0, $1)) }
        endpoint.excludes = { path, folder in folder ? path == "Samples" : path == "Skip" }
        service.omitChecksum = true
        let filtered = try endpoint.scan()
        try ensure(filtered.count == 1 && service.media == 1 && !service.listed.contains("folder") && events.isEmpty,
                   "excluded data was visited or fallback hashes counted as transfers")
        service.omitChecksum = false
        endpoint.excludes = nil
        let first = try endpoint.scan()["A.als"]!
        let renamed = try endpoint.move("A.als", to: "B.als", expected: first, recheck: {})
        let moved = try endpoint.move("B.als", to: "Samples/B.als", expected: renamed, recheck: {})
        let last = try endpoint.move("Samples/B.als", to: "Fresh/Final.als", expected: moved, recheck: {})
        try ensure(last.digest == first.digest && last.token == "one:4" && service.moved == 3 &&
                   events.isEmpty && service.media == 1, "metadata move changed identity or transferred contents")
        try endpoint.requireAbsent("Samples/B.als")
        try endpoint.requireAbsent("Missing/Parent/B.als")
        try refuse { try endpoint.requireAbsent("Fresh/Final.als") }
        try refuse { try endpoint.requireAbsent("Fresh/Final.als/Child") }
        let count = service.mutationIDs.count
        try refuse { try endpoint.move("Fresh/Final.als", to: "Skip", expected: last, recheck: {}) }
        try refuse { try endpoint.move("Fresh/Final.als", to: "B.als", expected: first, recheck: {}) }
        for capability in ["canMoveItemWithinDrive", "canRename", "canMoveChildrenWithinDrive", "canAddChildren"] {
            service.blocked = [capability]
            try refuse { try endpoint.move("Fresh/Final.als", to: "Samples/Next.als", expected: last, recheck: {}) }
        }
        service.blocked = []
        try refuse { try endpoint.move("Fresh/Final.als", to: "B.als", expected: last) {
            service.items["raced"] = .init(id:"raced", name:"B.als", data: Data([0]))
        } }
        try ensure(service.mutationIDs.count == count, "unapproved write")
        service.staleMove = true
        try refuse { try endpoint.move("Fresh/Final.als", to: "C.als", expected: last, recheck: {}) }
        service.staleMove = false
        service.fakeSuccess = true
        try refuse { try endpoint.move("Fresh/Final.als", to: "C.als", expected: last, recheck: {}) }
        service.fakeSuccess = false
        service.unexpectedItem = true
        try refuse { try endpoint.move("Fresh/Final.als", to: "C.als", expected: last, recheck: {}) }
        try ensure(service.items["intruder"]?.data == Data([99]), "concurrent duplicate name must survive")
    }

    static func diagnostics() throws {
        for withPeer in [false, true] {
            let fake = Mock()
            fake.indexAfterUpload = withPeer
            fake.indexAfterReadback = !withPeer
            let endpoint = try fake.drive()
            let peer = withPeer ? try fake.drive("peer") : nil
            var steps = [Int]()
            try endpoint.runTransferDiagnostic(peer: peer) { _, step, _ in steps.append(step) }
            try ensure(steps == Array(0...8) && fake.items.count == 2 && fake.items["created1"]?.trash == true &&
                       Set(fake.mutationIDs) == ["created1"], "diagnostic must operate only on its own generated ID")
            try ensure(fake.probes == 1 && fake.allocations == 1 && fake.rejected == 1 && fake.moved == 1 &&
                       fake.ranges == ["bytes=0-8388607", "bytes=8388608-8389380"] &&
                       fake.editor == (withPeer ? "Bearer peer" : "Bearer owner"), "resume offset or stale request")
        }
        let replaced = Mock()
        replaced.indexAfterUpload = true
        replaced.replaceRevision = true
        try refuse { try replaced.drive().runTransferDiagnostic { _,_,_ in } }
        try ensure(replaced.rejected == 0 && replaced.moved == 0 && replaced.media == 0,
                   "same bytes in a new content revision must stop the diagnostic before any follow-up action")
        let busy = Mock()
        busy.items["unrelated"] = .init(id:"unrelated", name: ".DS_Store", data: Data())
        try refuse { try busy.drive().runTransferDiagnostic { _,_,_ in } }
        try ensure(busy.mutationIDs.isEmpty, "occupied folder modified")
        for fault in ["stale", "corrupt", "offset", "race"] {
            let fake = Mock()
            fake.ignoreStale = fault == "stale"
            fake.corruptDownload = fault == "corrupt"
            fake.wrongRange = fault == "offset"
            try refuse(fault == "stale" ? "Expected HTTP 412" : "Automatic cleanup stopped") {
                try fake.drive().runTransferDiagnostic { _, step, _ in
                    if step == 7 && fault == "race" {
                        fake.items["created1"]!.version += 1
                        fake.items["created1"]!.data = Data([99])
                    }
                }
            }
            try ensure(!fake.items.values.contains(where: { $0.trash }), "cleanup attempted after failure")
            if fault == "race" { try ensure(fake.items["created1"]!.data == Data([99]), "lost external edit") }
        }
    }
}
