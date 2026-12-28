import Foundation
import CryptoKit
import Darwin

func validDriveID(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.count <= 512 && id.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
    }
}

struct DriveFolder {
    let id: String
    let key: String?

    var link: String { "https://drive.google.com/drive/folders/" + id + (key.map { "?resourcekey=" + $0 } ?? "") }

    fileprivate init(home: Void) { id = "root"; key = nil }

    init(_ input: String) throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let bad = FylSyncError("Paste a Google Drive folder link or folder ID.")
        if validDriveID(value) {
            id = value
            key = nil
        } else {
            guard let url = URLComponents(string: value), url.scheme == "https",
                  url.host?.lowercased() == "drive.google.com",
                  url.user == nil, url.password == nil, url.port == nil else { throw bad }
            let parts = url.path.split(separator: "/")
            guard parts.count >= 2, parts[parts.count - 2] == "folders",
                  let last = parts.last, validDriveID(String(last)) else { throw bad }
            id = String(last)
            key = url.queryItems?.first(where: { $0.name.lowercased() == "resourcekey" })?.value
            if let key, !validDriveID(key) { throw bad }
        }
        guard id != "root" else { throw FylSyncError("Choose a project folder within Google Drive.") }
    }
}

// Drive API v2 exposes File.etag as well as SHA-256 and version. A version
// identifies the previewed item. The strong ETag guards the mutating request.
private struct DriveFile: Decodable {
    struct Owner: Decodable { let displayName: String? }
    let owners: [Owner]?
    let modifiedDate: String?
    struct Parent: Decodable { let id: String }
    struct Labels: Decodable { let trashed: Bool }
    struct Permissions: Decodable {
        let canListChildren: Bool?
        let canDownload: Bool?
        let canTrash: Bool?
        let canModifyContent: Bool?
        let canAddChildren: Bool?
        let canRename: Bool?
        let canMoveItemWithinDrive: Bool?
        let canMoveChildrenWithinDrive: Bool?
    }

    let id: String
    let title: String
    let mimeType: String
    let parents: [Parent]?
    let labels: Labels
    let capabilities: Permissions
    let driveId: String?
    let resourceKey: String?
    let etag: String?
    let version: String
    let fileSize: String?
    let sha256Checksum: String?
    let headRevisionId: String?

    // Drive may advance the metadata version during indexing after a write.
    // Accept metadata drift during a read-back only with proof that the
    // binary revision, parent, title and content have not changed. All reviewed
    // preconditions before writes still use the exact version and strong tag.
    func confirms(_ original: DriveFile) -> Bool {
        guard original.id == id, original.title == title, original.labels.trashed == labels.trashed,
              original.parents?.map(\.id) == parents?.map(\.id) else { return false }
        if token == original.token {
            return headRevisionId == original.headRevisionId && fileSize == original.fileSize &&
                   sha256Checksum == original.sha256Checksum && mimeType == original.mimeType
        }
        guard let before = UInt64(original.version), let after = UInt64(version), after > before,
              let revision = original.headRevisionId, !revision.isEmpty, revision == headRevisionId,
              let hash = original.sha256Checksum, hash.count == 64, sha256Checksum == hash,
              original.fileSize == fileSize, original.mimeType == mimeType else { return false }
        return true
    }

    var isFolder: Bool { mimeType == "application/vnd.google-apps.folder" }
    var token: String { id + ":" + version }

    func preconditionTag() throws -> String {
        guard let tag = etag, tag.hasPrefix("\""), tag.hasSuffix("\""), tag.utf8.count >= 3,
              tag.utf8.dropFirst().dropLast().allSatisfy({ $0 > 32 && $0 < 127 && $0 != 34 }) else {
            throw FylSyncError("Drive provided no strong ETag. Update refused.")
        }
        return tag
    }

    func validate(parent: String? = nil) throws {
        guard validDriveID(id), UInt64(version) != nil, !labels.trashed,
              driveId.map(validDriveID) ?? true, resourceKey.map(validDriveID) ?? true else {
            throw FylSyncError("Drive item changed or returned invalid metadata. Compare again.")
        }
        if let parent, parents?.map(\.id) != [parent] {
            throw FylSyncError("Drive item moved or has ambiguous parents. Compare again.")
        }
        if isFolder {
            guard capabilities.canListChildren == true else {
                throw FylSyncError("Drive cannot list this folder. Check sharing permissions.", itemOnly: true)
            }
        } else {
            guard !mimeType.hasPrefix("application/vnd.google-apps."), capabilities.canDownload == true else {
                throw FylSyncError(mimeType.hasPrefix("application/vnd.google-apps.") ?
                    "This Google document or shortcut has no directly downloadable file." :
                    "Drive does not allow downloading this file.", itemOnly: true)
            }
        }
    }

    func size() throws -> Int {
        guard !isFolder, let value = fileSize, let bytes = Int(value), bytes >= 0 else {
            throw FylSyncError("Drive file size is invalid or unavailable: \(title)")
        }
        return bytes
    }
}

final class GoogleDrive: Endpoint {
    private static let fields = "id,title,mimeType,parents(id),labels(trashed),capabilities(canListChildren,canDownload,canTrash,canModifyContent,canAddChildren,canRename,canMoveItemWithinDrive,canMoveChildrenWithinDrive),driveId,resourceKey,etag,version,fileSize,sha256Checksum,headRevisionId"
    private let root: DriveFolder
    private let transport: DriveTransport
    private let access: () throws -> String
    private let cancelled: Cancelled
    // A diagnostic records the exact commit as observed by the writer.
    // Ordinary synchronization never adopts a new preview from this hook.
    private var probeCommit: ((DriveFile) -> Void)?
    private var keys: [String: String] = [:]
    private var folderIDs: [String: String] = [:]
    private var scannedPathsByID: [String: String] = [:]
    private var spellings: [String: [String: String]] = [:]
    private(set) var identity: String = ""
    var onTransfer: Report?
    var excludes: ((String, Bool) -> Bool)?
    // Position and newly transferred bytes. A resume starts at zero delta.
    var onBlock: ((Int64, Int64) -> Void)?
    private func reportBytes(_ label: String, _ count: Int, _ size: Int) {
        guard let onTransfer else { return }
        let percent = min(100, Int(Double(count) / Double(size) * 100))
        onTransfer(label, percent, 100)
    }

    var allowsParallelTransfers: Bool { transport.supportsParallelTransfers }

    // Never let two writes race to create the same Drive folder. The first
    // file under a new parent goes through the serial path and pins its ID.
    func hasPinnedParent(_ path: String) -> Bool {
        guard let slash = path.lastIndex(of: "/") else { return true }
        return folderIDs[String(path[..<slash])] != nil
    }

    // Each worker starts from the reviewed scan. Mutable metadata, callbacks
    // and resource-key updates are worker-local. Token refresh is serialized.
    init(workerFor parent: GoogleDrive, stopped: @escaping Cancelled) {
        root = parent.root
        transport = parent.transport
        access = parent.access
        cancelled = { [check = parent.cancelled] in stopped() || check() }
        identity = parent.identity
        myDriveID = parent.myDriveID
        keys = parent.keys
        folderIDs = parent.folderIDs
        spellings = parent.spellings
    }

    static func folderID(from value: String) throws -> String {
        try DriveFolder(value).id
    }

    convenience init(folder: String, accountID: String, cancelled: @escaping Cancelled = { false }) throws {
        try self.init(folder: folder, transport: DriveHTTP(), access: driveTokenProvider(accountID: accountID, cancelled: cancelled),
                      cancelled: cancelled)
        try requireAccount(accountID)
    }

    convenience init(folder: String, transport: DriveTransport, access: @escaping () throws -> String,
                     cancelled: @escaping Cancelled = { false }) throws {
        try self.init(root: DriveFolder(folder), transport: transport, access: access, cancelled: cancelled)
    }

    func requireAccount(_ id: String) throws {
        guard DriveLogin.valid(id), identity.hasPrefix("drive:" + id + ":") else { throw DriveLogin.unavailable }
    }

    private var myDriveID = ""
    private(set) var projectTitle: String?

    fileprivate init(root: DriveFolder, transport: DriveTransport, access: @escaping () throws -> String,
                     cancelled: @escaping Cancelled) throws {
        self.root = root
        self.transport = transport
        let tokenLock = NSLock()
        self.access = { try tokenLock.withLock { try access() } }
        self.cancelled = cancelled
        keys[root.id] = root.key
        struct About: Decodable { let permissionId: String; let rootFolderId: String }
        let account: About = try driveDecode(request("about", ["fields": "permissionId,rootFolderId"]))
        myDriveID = account.rootFolderId
        guard validDriveID(account.permissionId), validDriveID(myDriveID), account.rootFolderId != root.id else {
            throw FylSyncError("Choose a project folder within Drive and verify your Google account.")
        }
        identity = "drive:" + sha256(Data(account.permissionId.utf8)) + ":" + root.id
    }

    private func makeRequest(_ path: String, _ params: [String: String], method: String = "GET",
                         body: Data? = nil, type: String = "application/json", upload: Bool = false,
                         tag: String? = nil, resources: [String] = []) throws -> URLRequest {
        try driveCheck(cancelled)
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "www.googleapis.com"
        parts.path = (upload ? "/upload" : "") + "/drive/v2/" + path
        parts.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw FylSyncError("Invalid Drive request.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + (try access()), forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        var keyed = Set(resources)
        if path != "about" && path != "files/generateIds" { keyed.insert(root.id) }
        let header = keyed.compactMap { id in keys[id].map { id + "/" + $0 } }.joined(separator: ",")
        if !header.isEmpty { request.setValue(header, forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
        if let tag { request.setValue(tag, forHTTPHeaderField: "If-Match") }
        if let body {
            request.setValue(type, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private func request(_ path: String, _ params: [String: String], method: String = "GET",
                         body: Data? = nil, type: String = "application/json", upload: Bool = false,
                         tag: String? = nil, resources: [String] = [], limit: Int = 8 * 1024 * 1024,
                         requireRejectionOf probe: String? = nil) throws -> Data {
        let request = try makeRequest(path, params, method: method, body: body, type: type,
                                      upload: upload, tag: tag, resources: resources)
        let result = try transport.send(request, limit: limit, cancelled: cancelled)
        if let probe {
            guard result.status == 412 else {
                throw FylSyncError("Drive returned HTTP \(result.status) for a stale \(probe). Expected HTTP 412. Conditional changes are unverified. Do not sync this account.")
            }
            return Data()
        }
        return try result.checked()
    }

    private var metadata: [String: String] { ["fields": Self.fields, "supportsAllDrives": "true"] }

    private func get(_ id: String) throws -> DriveFile {
        let file: DriveFile = try driveDecode(request("files/" + id, metadata, resources: [id]))
        guard file.id == id else { throw stale() }
        try file.validate()
        if let key = file.resourceKey { keys[id] = key }
        return file
    }

    private func project() throws -> DriveFile {
        let folder = try get(root.id)
        guard folder.isFolder, folder.driveId != root.id else {
            throw FylSyncError("Choose a project folder inside Drive.")
        }
        return folder
    }

    private func folded(_ title: String) -> String {
        title.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    private func children(_ parent: DriveFile, named: String? = nil,
                          diagnosticIDs: Set<String>? = nil, scanning: Bool = false,
                          inventory: ScanInventory? = nil, prefix: String = "") throws -> [String: DriveFile] {
        struct Page: Decodable {
            let items: [DriveFile]
            let nextPageToken: String?
            let incompleteSearch: Bool?
        }
        var params = [
            "q": "'\(parent.id)' in parents and trashed = false",
            "fields": "nextPageToken,incompleteSearch,items(\(Self.fields))",
            "supportsAllDrives": "true", "includeItemsFromAllDrives": "true", "maxResults": "1000"
        ]
        // Diagnostic checks include all entries Drive exposes, even ignored
        // names, folders and items that can still be listed in Trash.
        if diagnosticIDs != nil { params["q"] = "'\(parent.id)' in parents" }
        // Full scans detect case and normalization collisions. For a single
        // operation ask Drive for just that title, preserving its exact spelling.
        if let named {
            let cached = spellings[parent.id]?[folded(named)]
            if let cached, cached != named { throw FylSyncError("Case conflict on Drive: \(named)") }
            let literal = driveLiteral(cached ?? named)
            params["q"] = "'\(parent.id)' in parents and trashed = false and title = \(literal)"
        }
        if let drive = parent.driveId {
            params["corpora"] = "drive"
            params["driveId"] = drive
        }
        var pages = Set<String>()
        var result: [String: DriveFile] = [:]
        var ambiguous = Set<String>()
        repeat {
            let page: Page = try driveDecode(request("files", params, resources: [parent.id]))
            guard page.incompleteSearch != true else { throw FylSyncError("Drive returned an incomplete file listing. Compare again.") }
            for item in page.items {
                if let ids = diagnosticIDs, !ids.contains(item.id) {
                    throw FylSyncError("Choose a completely empty Drive test folder. It must contain no files, hidden items or folders.")
                }
                if item.title.utf8.contains(47) {
                    guard let inventory else { throw FylSyncError("A Drive name contains a slash. Rename it before syncing.") }
                    inventory.skip(prefix + item.title, "A literal slash in a Drive name cannot be mapped to a local path.")
                    continue
                }
                guard !item.title.lowercased().hasPrefix(".fylsync-tmp-") else {
                    throw FylSyncError("Found a FylSync temporary item in Drive. Check it before syncing.")
                }
                if ignoreName(item.title) { continue }
                do { try validatePath(item.title) }
                catch let error as FylSyncError where error.itemOnly && inventory != nil {
                    inventory?.skip(prefix + item.title, error.message)
                    continue
                }
                if !scanning { try item.validate(parent: parent.id) }
                let name = folded(item.title)
                if let prior = result[name] {
                    guard let inventory else { throw FylSyncError("Duplicate or case-colliding Drive name: \(item.title). Resolve it in Drive first.") }
                    ambiguous.insert(name)
                    inventory.skip(prefix + prior.title, "Duplicate or case-colliding Drive name.")
                    inventory.skip(prefix + item.title, "Duplicate or case-colliding Drive name.")
                    continue
                }
                if !scanning, let key = item.resourceKey { keys[item.id] = key }
                result[name] = item
            }
            guard let next = page.nextPageToken else { break }
            guard !next.isEmpty, pages.insert(next).inserted else { throw stale() }
            params["pageToken"] = next
        } while true
        // Never descend into either member of a duplicate folder pair.
        for name in ambiguous { result.removeValue(forKey: name) }
        if let ids = diagnosticIDs, Set(result.values.map(\.id)) != ids { throw stale() }
        if named == nil { spellings[parent.id] = result.mapValues(\.title) }
        return result
    }

    private func media(_ item: DriveFile) throws -> Data {
        let count = try item.size()
        guard count <= transferBlock else { throw FylSyncError("Large files require streaming.") }
        let bytes = try request("files/" + item.id, ["supportsAllDrives": "true", "alt": "media"],
                                resources: [item.id], limit: count)
        guard bytes.count == count else { throw stale() }
        return bytes
    }

    private func stamp(_ item: DriveFile, path: String? = nil, meter: ScanMeter? = nil) throws -> Stamp {
        let count = try item.size()
        let digest: String
        if let hash = item.sha256Checksum {
            guard hash.utf8.count == 64, hash.allSatisfy(\.isHexDigit) else { throw stale() }
            digest = hash.lowercased()
        } else {
            var hash = SHA256()
            meter?.prepare(files: 1, bytes: Int64(count), cached: 0, matched: 0)
            meter?.begin(path ?? item.title, side: .right)
            try ranges(item, starting: 0) { block in
                hash.update(data: block)
                meter?.add(block.count)
            }
            digest = hexDigest(hash.finalize())
            guard try get(item.id).token == item.token else { throw stale() }
            meter?.checked()
        }
        return Stamp(digest: digest, size: Int64(count), token: item.token)
    }

    func scan() throws -> [String: Stamp] { try scan(inventory: nil) }

    func scan(inventory: ScanInventory?) throws -> [String: Stamp] {
        spellings.removeAll()
        scannedPathsByID.removeAll()
        let selectedFolder = try project()
        projectTitle = selectedFolder.title
        var todo = [("", selectedFolder)]
        var files: [String: Stamp] = [:]
        var seen: Set<String> = [root.id]
        var folders: [String: String] = [:]
        while let (prefix, folder) = todo.popLast() {
            for item in try children(folder, scanning: true, inventory: inventory, prefix: prefix).values {
                guard seen.insert(item.id).inserted else { throw stale() }
                let path = prefix + item.title
                if excludes?(path, item.isFolder) == true {
                    if !item.isFolder && excludes?(path, true) != true { inventory?.filteredFile(path) }
                    continue
                }
                do {
                    try validatePath(path)
                    try item.validate(parent: folder.id)
                    if !item.isFolder { _ = try item.size() }
                } catch let error as FylSyncError where error.itemOnly && inventory != nil {
                    inventory?.skip(path, error.message)
                    continue
                }
                inventory?.record(path, directory: item.isFolder)
                if let key = item.resourceKey { keys[item.id] = key }
                if item.isFolder {
                    folders[path] = item.id
                    todo.append((path + "/", item))
                } else {
                    if inventory?.metadataOnly != true {
                        let size = Int64(try item.size())
                        if let inventory, item.title.lowercased() == "autorun.inf" {
                            inventory.meter?.found(path, side: .right, size: size)
                            scannedPathsByID[item.id] = path
                            files[path] = try inventory.inspectAutorun(path, size: size, token: item.token,
                                                                       digest: item.sha256Checksum) {
                                let data = size == 0 ? Data() : try media(item)
                                guard try get(item.id).token == item.token else { throw stale() }
                                return data
                            }
                            continue
                        }
                        // Prefer the current server checksum. Reuse a streamed
                        // fallback only for the same item ID and Drive version.
                        let saved = inventory?.cached[path]
                        let hit = item.sha256Checksum == nil && saved?.token == item.token && saved?.size == size
                        inventory?.meter?.found(path, side: .right, size: size, cached: hit)
                        if hit, let saved { files[path] = saved }
                        else { files[path] = try stamp(item, path: path, meter: inventory?.meter) }
                    }
                    scannedPathsByID[item.id] = path
                }
            }
        }
        folderIDs = folders
        return files
    }

    // Drive can silently hide revoked items from a successful listing. Never
    // treat an absent name, HTTP 404, or an inaccessible file as a deletion.
    // Only request minimal metadata by historical ID: this item might have
    // moved outside the project. Never fetch its media to prove disappearance.
    func verifyDisappearance(of path: String, previousToken: String, previousDigest: String,
                             current: [String: Stamp]) throws {
        struct Evidence: Decodable {
            let id: String
            let version: String
            let labels: DriveFile.Labels
            let mimeType: String
            let sha256Checksum: String?
        }
        try validatePath(path)
        let unconfirmed = FylSyncError("Cannot verify the Drive removal of \(path). Check sharing, Trash and the original folder. The local file will be kept.")
        let parts = previousToken.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, validDriveID(String(parts[0])), let previousVersion = UInt64(parts[1]),
              current[path] == nil, previousDigest.utf8.count == 64, previousDigest.allSatisfy(\.isHexDigit)
        else { throw unconfirmed }
        let id = String(parts[0])
        var params = metadata
        params["fields"] = "id,version,labels(trashed),mimeType,sha256Checksum"
        let proof: Evidence
        do {
            proof = try driveDecode(request("files/" + id, params, resources: [id]))
        } catch {
            try driveCheck(cancelled)
            throw FylSyncError(unconfirmed.message + " " + error.localizedDescription)
        }
        guard proof.id == id, let version = UInt64(proof.version), version >= previousVersion,
              !proof.mimeType.hasPrefix("application/vnd.google-apps."),
              proof.sha256Checksum?.lowercased() == previousDigest else { throw unconfirmed }
        if proof.labels.trashed {
            guard scannedPathsByID[id] == nil else { throw unconfirmed }
        } else {
            // A rename of a containing folder can leave the child's version
            // unchanged. Check the entire new path back to the selected root.
            guard let moved = scannedPathsByID[id], moved != path,
                  let stamp = current[moved], stamp.digest == previousDigest,
                  stamp.token == id + ":" + proof.version,
                  let actual = try resolve(moved).2, actual.token == stamp.token,
                  actual.sha256Checksum?.lowercased() == previousDigest else { throw unconfirmed }
        }
        // The item may be gone but a replacement could have taken its place.
        // An entire old ancestor folder can also have been renamed or trashed.
        try requireAbsent(path)
    }

    func requireAbsent(_ path: String) throws {
        try validatePath(path)
        var parent = try project()
        var prefix = ""
        let components = path.components(separatedBy: "/")
        for (index, name) in components.enumerated() {
            prefix += (prefix.isEmpty ? "" : "/") + name
            guard let child = try find(name, in: parent) else {
                if folderIDs[prefix] != nil { throw stale() }
                return
            }
            guard index < components.count - 1, child.isFolder,
                  (folderIDs[prefix] ?? child.id) == child.id else { throw stale() }
            parent = child
        }
        throw stale()
    }

    private func stale() -> FylSyncError {
        FylSyncError("Drive changed or could not be verified. Compare again before continuing.")
    }

    private func find(_ title: String, in folder: DriveFile) throws -> DriveFile? {
        guard let item = try children(folder, named: title)[folded(title)] else { return nil }
        guard item.title == title else { throw FylSyncError("Case conflict on Drive: \(title)") }
        return item
    }

    private func resolve(_ path: String, create: Bool = false) throws -> (DriveFile, String, DriveFile?) {
        try validatePath(path)
        let names = path.components(separatedBy: "/")
        var parent = try project()
        var prefix = ""
        for name in names.dropLast() {
            prefix += (prefix.isEmpty ? "" : "/") + name
            if let existing = try find(name, in: parent) {
                guard existing.isFolder, (folderIDs[prefix] ?? existing.id) == existing.id else { throw stale() }
                parent = existing
            } else {
                guard create, folderIDs[prefix] == nil else { throw stale() }
                let folder = try insert(name, parent: parent, data: nil)
                guard folder.isFolder, try find(name, in: parent)?.id == folder.id else { throw stale() }
                folderIDs[prefix] = folder.id
                parent = folder
            }
        }
        let title = names[names.count - 1]
        guard let listed = try find(title, in: parent) else { return (parent, title, nil) }
        guard !listed.isFolder else { throw FylSyncError("A Drive folder already uses this file path: \(path)") }
        let item = try get(listed.id)
        try item.validate(parent: parent.id)
        guard item.title == title else { throw stale() }
        if item.token != listed.token {
            // An indexing update can land between LIST and GET. Confirm
            // freshness with a second lookup, never retry a mutation.
            guard item.confirms(listed), try find(title, in: parent)?.token == item.token else { throw stale() }
        }
        return (parent, title, item)
    }

    // Staging has already verified the downloaded bytes. Reject both a new
    // object at this name and a new revision of the original object.
    func requireCurrent(_ path: String, expected: Stamp) throws {
        guard let item = try resolve(path).2, item.token == expected.token,
              try item.size() == expected.size,
              item.sha256Checksum.map({ $0.lowercased() == expected.digest }) ?? true
        else { throw stale() }
    }

    func read(_ path: String, expected: Stamp) throws -> Data {
        guard let item = try resolve(path).2, try stamp(item) == expected else { throw stale() }
        let bytes = try media(item)
        guard sha256(bytes) == expected.digest, try get(item.id).token == item.token else { throw stale() }
        return bytes
    }

    private func insert(_ title: String, parent: DriveFile, data: Data?, diagnostic: Bool = false) throws -> DriveFile {
        guard parent.capabilities.canAddChildren == true else { throw FylSyncError("Drive does not allow adding files here.") }
        struct IDs: Decodable { let ids: [String] }
        let allocated: IDs = try driveDecode(request("files/generateIds", ["maxResults": "1"]))
        guard let id = allocated.ids.first, validDriveID(id) else { throw stale() }
        let meta = try JSONSerialization.data(withJSONObject: [
            "id": id, "title": title, "parents": [["id": parent.id]],
            "mimeType": data == nil ? "application/vnd.google-apps.folder" : "application/octet-stream"
        ])
        var params = metadata
        var type = "application/json"
        var body = meta
        if let data {
            let boundary = "fylsync-" + UUID().uuidString
            type = "multipart/related; boundary=" + boundary
            params["uploadType"] = "multipart"
            body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
            body.reserveCapacity(data.count + meta.count + 512)
            body.append(meta)
            body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        }
        if diagnostic {
            guard id != parent.id else { throw stale() }
            _ = try children(project(), diagnosticIDs: [])
        }
        let created: DriveFile = try driveDecode(request("files", params, method: "POST", body: body,
                                                        type: type, upload: data != nil, resources: [parent.id]))
        try created.validate(parent: parent.id)
        guard created.id == id, created.title == title else { throw stale() }
        return created
    }

    // The readiness probe and sync must exercise identical upload and Trash
    // routes. An explicitly rejected probe can never return file metadata.
    private func mutate(_ item: DriveFile, bytes: Data?, tag: String, probe: Bool = false) throws -> Data {
        if let bytes {
            var params = metadata
            params["uploadType"] = "media"
            params["newRevision"] = "true"
            return try request("files/" + item.id, params, method: "PUT", body: bytes,
                               type: "application/octet-stream", upload: true, tag: tag, resources: [item.id],
                               requireRejectionOf: probe ? "file update" : nil)
        }
        let body = try JSONSerialization.data(withJSONObject: ["labels": ["trashed": true]])
        return try request("files/" + item.id, metadata, method: "PUT", body: body, tag: tag,
                           resources: [item.id], requireRejectionOf: probe ? "Trash request" : nil)
    }

    @discardableResult
    func write(_ data: Data, to path: String, expected: Stamp?) throws -> Stamp {
        guard data.count <= 5_000_000 else { throw FylSyncError("Large uploads require a resumable session.") }
        let digest = sha256(data)
        let (parent, title, old) = try resolve(path, create: expected == nil)
        let saved: DriveFile
        if let expected {
            guard let old, try stamp(old) == expected else { throw stale() }
            guard old.capabilities.canModifyContent == true else { throw FylSyncError("Drive does not allow editing this file.") }
            saved = try driveDecode(mutate(old, bytes: data, tag: old.preconditionTag()))
            guard saved.id == old.id, saved.token != old.token else { throw stale() }
        } else {
            guard old == nil else { throw stale() }
            saved = try insert(title, parent: parent, data: data)
        }
        try saved.validate(parent: parent.id)
        guard saved.title == title, let current = try resolve(path).2, current.confirms(saved) else { throw stale() }
        let actual = try stamp(current)
        guard actual.digest == digest, actual.size == data.count else { throw stale() }
        probeCommit?(current)
        return actual
    }

    func remove(_ path: String, expected: Stamp) throws {
        guard let item = try resolve(path).2, try stamp(item) == expected else { throw stale() }
        guard item.capabilities.canTrash == true else {
            throw FylSyncError("Drive doesn’t allow you to move this file to Trash. Ask the owner to handle it.")
        }
        let result: DriveFile = try driveDecode(mutate(item, bytes: nil, tag: item.preconditionTag()))
        guard result.id == item.id, result.labels.trashed, try resolve(path).2 == nil else { throw stale() }
    }

    private func settleProbe() throws {
        // Only the interactive synthetic test immediately edits its own upload.
        // Give Drive time to publish its indexing updates before the next step.
        #if !FYLSYNC_TESTS
        for _ in 0..<25 { try driveCheck(cancelled); Thread.sleep(forTimeInterval: 0.1) }
        #endif
    }

    /// Only call following explicit consent for a dedicated empty test folder.
    /// No automatic cleanup on failure: a collaborator may have edited the file.
    func runDiagnostic(progress: @escaping Report) throws {
        progress("Checking the empty Drive folder", 0, 6)
        let folder = try project()
        _ = try children(folder, diagnosticIDs: [])
        guard folder.capabilities.canAddChildren == true else {
            throw FylSyncError("Choose an empty test folder where you can add files.")
        }
        let nonce = UUID().uuidString
        let name = "FylSync check \(nonce).txt"
        let first = Data("FylSync Drive check \(nonce) · 1\n".utf8)
        let second = Data("FylSync Drive check \(nonce) · 2\n".utf8)
        do {
            progress("Creating one test file", 1, 6)
            let created = try insert(name, parent: folder, data: first, diagnostic: true)
            // insert already verified the server-allocated ID against the
            // response. Never use an ID obtained by a name lookup as a target.
            let id = created.id
            func verified(_ expected: DriveFile, _ bytes: Data) throws -> DriveFile {
                let visible = try children(project(), diagnosticIDs: [id])
                guard visible[folded(name)]?.confirms(expected) == true else { throw stale() }
                let item = try get(id)
                try item.validate(parent: folder.id)
                guard item.title == name, item.confirms(expected), try item.size() == bytes.count,
                      item.sha256Checksum?.lowercased() == sha256(bytes),
                      item.capabilities.canModifyContent == true, item.capabilities.canTrash == true else {
                    throw FylSyncError("Could not confirm the test file’s identity, contents or editing and Trash permissions.")
                }
                let tag = try item.preconditionTag()
                guard try media(item) == bytes else { throw FylSyncError("Drive test download did not match the upload.") }
                let fresh = try get(id)
                try fresh.validate(parent: folder.id)
                guard fresh.confirms(item), fresh.title == name, try fresh.preconditionTag() == tag,
                      fresh.sha256Checksum == item.sha256Checksum else { throw stale() }
                return fresh
            }
            progress("Verifying the download and updating the test file", 2, 6)
            try settleProbe()
            let original = try verified(created, first)
            let oldTag = try original.preconditionTag()
            let updated: DriveFile = try driveDecode(mutate(original, bytes: second, tag: oldTag))
            try updated.validate(parent: folder.id)
            guard updated.id == id, updated.title == name, updated.token != original.token else { throw stale() }
            progress("Testing rejection of a stale update", 3, 6)
            try settleProbe()
            let current = try verified(updated, second)
            let newTag = try current.preconditionTag()
            guard oldTag != newTag else { throw FylSyncError("Drive did not change its ETag after an update.") }
            _ = try mutate(current, bytes: first, tag: oldTag, probe: true)
            progress("Testing rejection of a stale Trash request", 4, 6)
            let beforeTrashProbe = try verified(updated, second)
            guard try beforeTrashProbe.preconditionTag() == newTag else { throw stale() }
            _ = try mutate(beforeTrashProbe, bytes: nil, tag: oldTag, probe: true)
            progress("Moving the verified test file to Trash", 5, 6)
            let final = try verified(updated, second)
            guard try final.preconditionTag() == newTag else { throw stale() }
            let result: DriveFile = try driveDecode(mutate(final, bytes: nil, tag: newTag))
            guard result.id == id, result.labels.trashed, result.token != final.token else { throw stale() }
            let trashed: DriveFile = try driveDecode(request("files/" + id, metadata, resources: [id]))
            guard trashed.id == id, trashed.token == result.token, trashed.title == name, trashed.labels.trashed,
                  trashed.sha256Checksum?.lowercased() == sha256(second),
                  try find(name, in: project()) == nil else { throw stale() }
            progress("Drive check passed", 6, 6)
        } catch {
            throw FylSyncError("\(error.localizedDescription)\nThe file “\(name)” may remain in the test folder or Drive Trash. Check it manually.")
        }
    }
}

// Partial bytes live outside the project. A completed download becomes a
// recovery copy only after its reviewed digest and Drive revision both match.
extension GoogleDrive {
    private func ranges(_ item: DriveFile, starting start: Int, capturing: Bool = false,
                        consume: (Data) throws -> Void) throws {
        let total = try item.size()
        if total <= transferBlock {
            guard start == 0 else { throw stale() }
            try consume(media(item))
            return
        }
        var offset = start
        let label = (start > 0 ? "Resuming download · " : "Downloading · ") + item.title
        if capturing {
            if start > 0 { onBlock?(Int64(start), 0) }
            reportBytes(label, start, total)
        }
        while offset < total {
            let count = min(transferBlock, total - offset)
            let end = offset + count - 1
            try autoreleasepool {
                // Drive's metadata ETag is not the media representation's ETag.
                // Never publish partial data. The assembled SHA-256 and exact
                // metadata version are both verified before staging succeeds.
                var req = try makeRequest("files/" + item.id, ["supportsAllDrives": "true", "alt": "media"],
                                          resources: [item.id])
                req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                let response = try transport.send(req, limit: count, cancelled: cancelled)
                guard response.status == 206, response.contentRange == "bytes \(offset)-\(end)/\(total)",
                      response.body.count == count else {
                    if response.status >= 400 { _ = try response.checked() }
                    throw FylSyncError("Drive did not return the exact requested byte range. Download stopped.")
                }
                try driveCheck(cancelled)
                try consume(response.body)
            }
            offset += count
            if capturing {
                onBlock?(Int64(offset), Int64(count))
                reportBytes(label, offset, total)
            }
        }
    }

    private func transferKey(_ parts: [String]) throws -> String {
        sha256(try JSONEncoder().encode([identity] + parts))
    }

    func capture(_ path: String, expected: Stamp, stage: URL, cache: URL) throws {
        guard let item = try resolve(path).2, item.token == expected.token, try item.size() == expected.size,
              item.sha256Checksum.map({ $0.lowercased() == expected.digest }) ?? true else { throw stale() }
        let key = try transferKey(["download", path, expected.token, expected.digest, String(expected.size)])
        let part = cache.appendingPathComponent(key + ".part")
        let file = try Descriptor(open(part.path, O_RDWR | O_CLOEXEC | O_NONBLOCK | O_CREAT | O_NOFOLLOW_ANY, 0o600), "download")
        let info = try file.info()
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0, info.st_size <= expected.size, info.st_size >= 0 else {
            throw FylSyncError("Unsafe partial download. Check the FylSync transfer cache.")
        }
        // A process may have died part way through a write. Re-fetch that
        // chunk. A corrupted prefix can never pass the final full-file hash.
        let size = Int(info.st_size)
        let start = expected.size <= transferBlock ? 0 :
            (info.st_size == expected.size ? size : size - size % transferBlock)
        guard ftruncate(file.raw, Int64(start)) == 0, lseek(file.raw, Int64(start), SEEK_SET) == start else {
            throw FylSyncError("Could not resume the partial download.")
        }
        try ranges(item, starting: start, capturing: true) { try file.writeAll($0) }
        let verified: StagedFile
        do { verified = try StagedFile(part, stamp: expected, cancelled: cancelled) }
        catch {
            if !(error is CancellationError) { _ = unlink(part.path) }
            throw error
        }
        try requireCurrent(path, expected: expected)
        try verified.check()
        let folder = try Descriptor(open(stage.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY), "recovery")
        guard renameatx_np(AT_FDCWD, part.path, folder.raw, stage.lastPathComponent, UInt32(RENAME_EXCL)) == 0,
              fsync(folder.raw) == 0 else { throw FylSyncError("Cannot save the verified download in recovery.") }
        if expected.size <= transferBlock { onBlock?(expected.size, expected.size) }
    }

    func install(_ source: StagedFile, to path: String, expected: Stamp?, cache: URL,
                 recheck: () throws -> Void) throws -> Stamp {
        if source.stamp.size <= 5_000_000 {
            let bytes = try source.chunk(at: 0, count: Int(source.stamp.size))
            try recheck()
            let saved = try write(bytes, to: path, expected: expected)
            onBlock?(saved.size, saved.size)
            return saved
        }
        return try resumable(source, path, expected, cache, recheck)
    }
}

extension GoogleDrive {
    private func resumable(_ source: StagedFile, _ path: String, _ expected: Stamp?, _ cache: URL,
                           _ recheck: () throws -> Void) throws -> Stamp {
        let input = source.stamp
        let (parent, title, old) = try resolve(path, create: expected == nil)
        let tag: String?
        if let expected {
            guard let old, try stamp(old) == expected, old.capabilities.canModifyContent == true else { throw stale() }
            tag = try old.preconditionTag()
        } else {
            guard old == nil, parent.capabilities.canAddChildren == true else { throw stale() }
            tag = nil
        }
        // Bind the capability to this job (cache directory), user, folder,
        // path, reviewed source and exact destination revision.
        let key = try transferKey(["upload", parent.id, path, input.digest, String(input.size), input.token,
                                   expected?.token ?? "", expected?.digest ?? "", tag ?? ""])
        let route = old.map { "files/" + $0.id } ?? "files"
        let upload = DriveUpload(transport: transport, cancelled: cancelled,
                                 checkpoint: cache.appendingPathComponent(key + ".upload"),
                                 route: route, total: input.size)
        let resources = [parent.id] + (old.map { [$0.id] } ?? [])
        func fresh() throws {
            let (current, _, target) = try resolve(path)
            guard current.id == parent.id, target?.token == old?.token, try target?.preconditionTag() == tag,
                  target?.capabilities.canModifyContent ?? (current.capabilities.canAddChildren == true) else {
                throw stale()
            }
            try recheck()
            try source.check()
        }
        func put(_ url: URL, _ offset: Int64, _ data: Data?) throws -> DriveResponse {
            let req = try makeRequest(route, [:], method: "PUT", upload: true, tag: tag, resources: resources)
            if let data, offset + Int64(data.count) == input.size { try fresh() }
            return try upload.send(req, url: url, offset: offset, bytes: data)
        }
        func finish(_ response: DriveResponse, id: String) throws -> Stamp {
            let saved: DriveFile = try driveDecode(response.checked())
            try saved.validate(parent: parent.id)
            guard saved.id == id, saved.title == title, saved.token != old?.token,
                  let current = try resolve(path).2, current.confirms(saved) else { throw stale() }
            let actual = try stamp(current)
            guard actual.digest == input.digest, actual.size == input.size else { throw stale() }
            probeCommit?(current)
            _ = unlink(upload.checkpoint.path)
            return actual
        }

        var id = old?.id
        var session: URL?
        var offset: Int64 = 0
        if let prior = try upload.restore() {
            guard validDriveID(prior.id), prior.id != parent.id, id == nil || prior.id == id else { throw stale() }
            id = prior.id
            let reply = try put(prior.url, 0, nil)
            switch reply.status {
            case 200, 201:
                let saved = try finish(reply, id: prior.id)
                onBlock?(input.size, 0)
                return saved
            case 404, 410:
                // Expired. Reuse even the allocated create ID so an ambiguous
                // earlier commit can never create a second copy on this retry.
                try fresh()
            default:
                offset = try upload.offset(reply, sentThrough: input.size, after: -1)
                onBlock?(offset, 0)
                session = prior.url
            }
        }
        if id == nil {
            struct IDs: Decodable { let ids: [String] }
            let ids: IDs = try driveDecode(request("files/generateIds", ["maxResults": "1"]))
            id = ids.ids.first
        }
        guard let id, validDriveID(id), id != parent.id else { throw stale() }
        if session == nil {
            var params = metadata
            params["uploadType"] = "resumable"
            if old != nil { params["newRevision"] = "true" }
            let meta: [String: Any] = old != nil ? [:] : [
                "id": id, "title": title, "parents": [["id": parent.id]], "mimeType": "application/octet-stream"
            ]
            let body = try JSONSerialization.data(withJSONObject: meta)
            var req = try makeRequest(route, params, method: old == nil ? "POST" : "PUT", body: body,
                                      upload: true, tag: tag, resources: resources)
            req.setValue("application/octet-stream", forHTTPHeaderField: "X-Upload-Content-Type")
            req.setValue(String(input.size), forHTTPHeaderField: "X-Upload-Content-Length")
            let response = try transport.send(req, limit: transferBlock, cancelled: cancelled)
            session = try upload.save(response, id: id)
        }
        guard let session else { throw stale() }
        let label = (offset > 0 ? "Resuming upload · " : "Uploading · ") + title
        while offset < input.size {
            reportBytes(label, Int(offset), Int(input.size))
            let count = min(transferBlock, Int(input.size - offset))
            let end = offset + Int64(count)
            let response = try autoreleasepool {
                try put(session, offset, source.chunk(at: offset, count: count))
            }
            if response.status == 200 || response.status == 201 {
                guard end == input.size else { throw stale() }
                let saved = try finish(response, id: id)
                onBlock?(end, end - offset)
                return saved
            }
            let previous = offset
            offset = try upload.offset(response, sentThrough: end, after: previous)
            onBlock?(offset, offset - previous)
        }
        throw stale()
    }
}

extension GoogleDrive {
    // One conditional metadata request preserves file identity and revisions.
    // Drive allows duplicate titles. Never overwrite a destination or silently retry.
    @discardableResult
    func move(_ path: String, to newPath: String, expected: Stamp,
              recheck: () throws -> Void) throws -> Stamp {
        try validatePath(path)
        try validatePath(newPath)
        guard folded(path) != folded(newPath) else { throw stale() }
        let (origin, oldName, original) = try resolve(path)
        guard let original, original.token == expected.token, try stamp(original) == expected else { throw stale() }
        let tag = try original.preconditionTag()
        let rename = oldName != newPath.components(separatedBy: "/").last
        let relocating = (path as NSString).deletingLastPathComponent != (newPath as NSString).deletingLastPathComponent
        func authorized(_ item: DriveFile, _ source: DriveFile) -> Bool {
            (!rename || item.capabilities.canRename == true) &&
            (!relocating || (item.capabilities.canMoveItemWithinDrive == true &&
                             source.capabilities.canMoveChildrenWithinDrive == true))
        }
        guard authorized(original, origin) else {
            throw FylSyncError("Drive does not permit this move or rename.")
        }
        try recheck()
        let (destination, title, occupied) = try resolve(newPath, create: true)
        guard occupied == nil else { throw FylSyncError("A Drive item already exists at \(newPath).") }
        guard (destination.id != origin.id) == relocating,
              destination.driveId == origin.driveId, original.driveId == origin.driveId,
              !relocating || destination.capabilities.canAddChildren == true else {
            throw FylSyncError("Drive does not permit this destination.")
        }
        var params = metadata
        if relocating {
            params["addParents"] = destination.id
            params["removeParents"] = origin.id
        }
        let body = try JSONSerialization.data(withJSONObject: rename ? ["title": title] : [:])
        // Resolve both paths again in case creating a new parent took time.
        try recheck()
        let (from, _, current) = try resolve(path)
        guard let current, from.id == origin.id, current.token == expected.token,
              authorized(current, from), try current.preconditionTag() == tag,
              try current.size() == expected.size,
              current.sha256Checksum.map({ $0.lowercased() == expected.digest }) ?? true else { throw stale() }
        let (to, _, replacement) = try resolve(newPath)
        guard to.id == destination.id, replacement == nil,
              !relocating || to.capabilities.canAddChildren == true else { throw stale() }
        let result: DriveFile = try driveDecode(request("files/" + current.id, params, method: "PUT", body: body,
                                                       tag: tag, resources: [current.id, from.id, to.id]))
        try result.validate(parent: destination.id)
        guard result.id == current.id, result.title == title, result.token != current.token,
              try resolve(path).2 == nil, let moved = try resolve(newPath).2,
              moved.confirms(result) else { throw stale() }
        let verified = try stamp(moved)
        guard verified.digest == expected.digest, verified.size == expected.size else { throw stale() }
        scannedPathsByID[current.id] = newPath
        return verified
    }
}

extension GoogleDrive {
    /// Explicitly authorized test of real transfer paths, using one synthetic
    /// file in a dedicated empty folder. A second client makes the competing
    /// edit after the first client's final metadata check.
    func runTransferDiagnostic(peer: GoogleDrive? = nil, progress: @escaping Report) throws {
        progress("Checking the dedicated test folder", 0, 8)
        let folder = try project()
        _ = try children(folder, diagnosticIDs: [])
        guard folder.capabilities.canAddChildren == true, peer !== self,
              peer == nil || peer?.root.id == folder.id else {
            throw FylSyncError("Both clients must use the same empty, writable test folder.")
        }
        let link = "https://drive.google.com/drive/folders/" + folder.id + (root.key.map { "?resourcekey=" + $0 } ?? "")
        let other = try peer ?? GoogleDrive(folder: link, transport: transport, access: access, cancelled: cancelled)
        _ = try other.children(other.project(), diagnosticIDs: [])
        let nonce = UUID().uuidString
        let name = "FylSync transfer \(nonce).bin"
        let renamed = "FylSync verified \(nonce).bin"
        let probe = TransferProbe(transport, parent: folder.id, name: name)
        let client = try GoogleDrive(folder: link, transport: probe, access: access, cancelled: cancelled)
        guard client.identity == identity else { throw stale() }
        #if FYLSYNC_TESTS
        let scratch = SyncService.home.deletingLastPathComponent()
        #else
        let scratch = FileManager.default.temporaryDirectory
        #endif
        // Foundation can shorten /private/var back to the /var symlink.
        // The staging code intentionally opens only physical paths.
        guard let physical = realpath(scratch.path, nil) else {
            throw FylSyncError("Cannot locate a private transfer test folder.")
        }
        defer { free(physical) }
        let tmp = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("FylSync-probe-" + nonce, isDirectory: true)
        guard mkdir(tmp.path, 0o700) == 0 else { throw FylSyncError("Cannot create a private transfer test folder.") }
        defer { try? FileManager.default.removeItem(at: tmp) }
        func stage(_ marker: UInt8) throws -> StagedFile {
            var bytes = Data(repeating: marker, count: probe.total)
            bytes.replaceSubrange(0..<nonce.utf8.count, with: nonce.utf8)
            let url = tmp.appendingPathComponent("block-\(marker)")
            try persist(bytes, url)
            let stamp = Stamp(digest: sha256(bytes), size: Int64(bytes.count), token: nonce + "-\(marker)")
            return try StagedFile(url, stamp: stamp, cancelled: cancelled)
        }
        let first = try stage(1)
        let second = try stage(2)
        let tiny = Data("FylSync concurrent test edit \(nonce)\n".utf8)
        let downloaded = tmp.appendingPathComponent("received")
        var recorded: DriveFile?
        client.probeCommit = { recorded = $0 }
        other.probeCommit = { recorded = $0 }
        defer { client.probeCommit = nil; other.probeCommit = nil }
        var phase = "creating the test item"
        do {
            progress("Interrupting a synthetic upload", 1, 8)
            _ = try children(project(), diagnosticIDs: [])
            func empty() throws { _ = try children(project(), diagnosticIDs: []) }
            do {
                _ = try client.install(first, to: name, expected: nil, cache: tmp, recheck: empty)
                throw stale()
            } catch TransferProbe.Stop.upload {}
            try driveCheck(cancelled)
            guard let id = probe.fileID, validDriveID(id) else { throw stale() }
            func verify(_ endpoint: GoogleDrive, _ title: String, _ stamp: Stamp) throws {
                let visible = try endpoint.children(endpoint.project(), diagnosticIDs: [id])
                guard let file = visible[folded(title)], file.id == id, file.title == title,
                      file.token == stamp.token, file.sha256Checksum?.lowercased() == stamp.digest,
                      file.capabilities.canDownload == true else { throw stale() }
                try endpoint.requireCurrent(title, expected: stamp)
            }
            progress("Resuming the upload from Drive’s acknowledged position", 2, 8)
            phase = "resuming the upload"
            let created = try client.install(first, to: name, expected: nil, cache: tmp, recheck: empty)
            func settled(_ written: Stamp) throws -> Stamp {
                guard let before = recorded, before.id == id, before.title == name,
                      before.token == written.token, before.sha256Checksum?.lowercased() == written.digest,
                      try before.size() == written.size else {
                    throw FylSyncError("The test writer could not verify the committed binary revision.")
                }
                recorded = nil
                try settleProbe()
                guard let after = try resolve(name).2, after.confirms(before),
                      after.sha256Checksum?.lowercased() == written.digest else {
                    throw FylSyncError("The uploaded test revision changed during verification.")
                }
                return try stamp(after)
            }
            phase = "checking the resumed upload"
            let initial = try settled(created)
            guard initial.digest == first.stamp.digest, initial.size == first.stamp.size else { throw stale() }
            try verify(self, name, initial)
            try verify(other, name, initial)
            phase = "starting the range download"
            progress("Interrupting the download after one block", 3, 8)
            do {
                try client.capture(name, expected: initial, stage: downloaded, cache: tmp)
                throw stale()
            } catch TransferProbe.Stop.download {}
            phase = "resuming the range download"
            progress("Resuming and comparing every downloaded byte", 4, 8)
            try client.capture(name, expected: initial, stage: downloaded, cache: tmp)
            guard try Data(contentsOf: downloaded) == first.chunk(at: 0, count: transferBlock) +
                first.chunk(at: Int64(transferBlock), count: probe.total - transferBlock) else { throw stale() }
            progress("Testing a competing edit before the final upload block", 5, 8)
            phase = "opening the competing upload"
            var winner: Stamp?
            do {
                _ = try client.install(second, to: name, expected: initial, cache: tmp) {
                    try driveCheck(self.cancelled)
                    try verify(self, name, initial)
                    try verify(other, name, initial)
                    phase = "checking the competing edit"
                    let accepted = try settled(other.write(tiny, to: name, expected: initial))
                    try verify(self, name, accepted)
                    guard try self.read(name, expected: accepted) == tiny else { throw self.stale() }
                    winner = accepted
                    phase = "rejecting the outdated upload"
                    probe.competingEditVerified = true
                }
                throw stale()
            } catch TransferProbe.Stop.rejected {}
            phase = "verifying the winning edit"
            guard let winner else { throw stale() }
            progress("Verifying the winning edit and renaming its Drive file", 6, 8)
            try verify(self, name, winner)
            guard try read(name, expected: winner) == tiny else { throw stale() }
            phase = "renaming the test item"
            let moved = try move(name, to: renamed, expected: winner) {
                try verify(self, name, winner)
            }
            try verify(self, renamed, moved)
            try verify(other, renamed, moved)
            guard try other.read(renamed, expected: moved) == tiny else { throw stale() }
            progress("Moving only the verified test file to Trash", 7, 8)
            try verify(self, renamed, moved)
            phase = "verifying Trash"
            try remove(renamed, expected: moved)
            let trash: DriveFile = try driveDecode(request("files/" + id, metadata, resources: [id]))
            guard trash.id == id, trash.title == renamed, trash.labels.trashed,
                  trash.sha256Checksum?.lowercased() == moved.digest else { throw stale() }
            progress("Verified both restarts, competing edit, rename and Trash", 8, 8)
        } catch {
            throw FylSyncError("Stopped while \(phase). \(error.localizedDescription)\nCheck the test folder and Drive Trash for “\(name)” or “\(renamed)”. Automatic cleanup stopped to protect any new edits.")
        }
    }
}

// Shares Drive transport, authentication, resource keys and verified creation
// with sync. Browsing is serial and never runs the recursive project scanner.
extension GoogleDrive {
    final class Navigator: FolderBrowsing {
        private let api: GoogleDrive
        private static let fields = GoogleDrive.fields + ",modifiedDate,owners(displayName)"

        convenience init(accountID: String, cancelled: @escaping Cancelled) throws {
            try self.init(transport: DriveHTTP(), access: driveTokenProvider(accountID: accountID, cancelled: cancelled), cancelled: cancelled)
            try api.requireAccount(accountID)
        }

        init(transport: DriveTransport, access: @escaping () throws -> String,
             cancelled: @escaping Cancelled = { false }) throws {
            api = try GoogleDrive(root: DriveFolder(home: ()), transport: transport, access: access, cancelled: cancelled)
        }

        private func choice(_ file: DriveFile) -> DriveChoice {
            DriveChoice(id: file.id, name: file.title, key: file.resourceKey ?? api.keys[file.id],
                        canCreate: file.capabilities.canAddChildren == true,
                        modified: file.modifiedDate, owner: file.owners?.first?.displayName)
        }

        private func folder(_ id: String, key: String? = nil, allowHome: Bool = false) throws -> DriveFile {
            guard validDriveID(id), key.map(validDriveID) ?? true, id != "root",
                  allowHome || id != api.myDriveID else { throw FolderProblem.invalid }
            if let key { api.keys[id] = key }
            let req = try api.makeRequest("files/" + id, api.metadata, resources: [id])
            let response = try api.transport.send(req, limit: 512 * 1024, cancelled: api.cancelled)
            if response.status == 404 { throw FolderProblem.missing }
            if response.status == 403 { throw FolderProblem.denied }
            let file: DriveFile = try driveDecode(response.checked())
            guard file.id == id else { throw FolderProblem.changed }
            guard !file.labels.trashed else { throw FolderProblem.trashed }
            guard file.isFolder, file.driveId != id, !file.title.isEmpty else { throw FolderProblem.invalid }
            guard file.capabilities.canListChildren == true else { throw FolderProblem.denied }
            try file.validate()
            if let key = file.resourceKey { api.keys[id] = key }
            return file
        }

        func resolve(_ link: String) throws -> DriveChoice {
            let parsed = try DriveFolder(link)
            return choice(try folder(parsed.id, key: parsed.key))
        }

        private func parent(_ location: FolderLocation) throws -> DriveFile? {
            if let target = location.current { return try folder(target.id, key: target.key) }
            if location.section == .home && location.search.isEmpty {
                return try folder(api.myDriveID, allowHome: true)
            }
            return nil
        }

        private func parameters(_ parent: DriveFile?) -> [String:String] {
            var query = ["maxResults":"100", "supportsAllDrives":"true", "includeItemsFromAllDrives":"true"]
            if let id = parent?.driveId {
                query["corpora"] = "drive"
                query["driveId"] = id
            }
            return query
        }

        func list(_ location: FolderLocation, page: String?) throws -> FolderPage {
            let root = try parent(location)
            var conditions = ["trashed = false", "mimeType = 'application/vnd.google-apps.folder'"]
            if let root { conditions.append(driveLiteral(root.id) + " in parents") }
            else if !location.search.isEmpty { conditions.append("title contains " + driveLiteral(location.search)) }
            else if location.section == .shared { conditions.append("sharedWithMe") }
            else { conditions.append("starred = true") }
            var params = parameters(root)
            params["orderBy"] = "title_natural"
            params["q"] = conditions.joined(separator: " and ")
            params["fields"] = "nextPageToken,incompleteSearch,items(\(Self.fields))"
            params["pageToken"] = page
            struct Page: Decodable {
                let items: [DriveFile]
                let incompleteSearch: Bool?
                let nextPageToken: String?
            }
            let data: Page = try driveDecode(api.request("files", params, resources: root.map { [$0.id] } ?? []))
            guard data.incompleteSearch != true else {
                throw FylSyncError("Drive returned only part of the folder list. Refresh to try again.")
            }
            var rows = [DriveChoice]()
            for file in data.items {
                try driveCheck(api.cancelled)
                guard file.isFolder, !file.labels.trashed, !file.title.isEmpty, file.id != api.myDriveID,
                      file.capabilities.canListChildren == true, file.driveId != file.id else { continue }
                try file.validate(parent: root?.id)
                if let key = file.resourceKey { api.keys[file.id] = key }
                rows.append(choice(file))
            }
            return FolderPage(items: rows, more: data.nextPageToken, parent: root.map(choice))
        }

        func create(_ name: String, in location: FolderLocation) throws -> DriveChoice {
            let title = try newDriveFolderName(name)
            guard location.canCreate, let target = try parent(location),
                  target.capabilities.canAddChildren == true else { throw FolderProblem.denied }
            if let shown = location.current, shown.name != target.title { throw FolderProblem.changed }
            struct Matches: Decodable {
                struct Item: Decodable { let id: String }
                let items: [Item]
                let nextPageToken: String?
                let incompleteSearch: Bool?
            }
            var params = parameters(target)
            params["q"] = driveLiteral(target.id) + " in parents and trashed = false and title = " + driveLiteral(title)
            params["fields"] = "nextPageToken,incompleteSearch,items(id)"
            let matches: Matches = try driveDecode(api.request("files", params, resources: [target.id]))
            guard matches.items.isEmpty else { throw FolderProblem.duplicate }
            guard matches.nextPageToken == nil, matches.incompleteSearch != true else { throw FolderProblem.changed }
            do {
                let created = try api.insert(title, parent: target, data: nil)
                let confirmed = try folder(created.id, key: created.resourceKey)
                try confirmed.validate(parent: target.id)
                guard confirmed.title == title else { throw FolderProblem.changed }
                return choice(confirmed)
            } catch { throw FolderProblem.uncertain }
        }
    }
}
