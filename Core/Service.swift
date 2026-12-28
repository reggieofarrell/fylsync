// FylSync. GPL-3.0. Manual, content-based, fail-closed reconciliation.
// No sync state is placed in the project or shared with another client.
import Foundation
import Darwin

func foldName(_ s: String) -> String {
    s.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
}
func overlaps(_ a: String, _ b: String) -> Bool {
    let x = foldName(a), y = foldName(b)
    return x == y || x.utf8.starts(with: (y + "/").utf8) || y.utf8.starts(with: (x + "/").utf8)
}
private let fm = FileManager.default
func makePrivate(_ url: URL, within boundary: String? = nil) throws {
    var pending = [String]()
    var location = url
    var st = stat()
    while lstat(location.path, &st) != 0 {
        guard errno == ENOENT, location.path != "/", location.path != boundary else { throw posixFailure("Cannot access",location.path) }
        pending.append(location.lastPathComponent)
        location.deleteLastPathComponent()
    }
    if !pending.isEmpty {
        var pin = try Descriptor(open(location.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY),location.path)
        for part in pending.reversed() {
            guard mkdirat(pin.raw, part, 0o700) == 0 || errno == EEXIST else { throw posixFailure("Cannot create folder",part) }
            guard fsync(pin.raw) == 0 else { throw posixFailure("Cannot flush recovery directory",part) }
            pin = try Descriptor(openat(pin.raw, part, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY),part)
        }
    }
    let folder = try Descriptor(open(url.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY), url.path)
    let s = try folder.info()
    guard s.st_uid == geteuid() && s.st_mode & 0o022 == 0 else { throw FylSyncError("Unsafe recovery folder permissions. Check \(url.path).") }
}
private func encode<T: Encodable>(_ object: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    return try encoder.encode(object)
}
func persist(_ data: Data, _ url: URL) throws {
    let dir = url.deletingLastPathComponent()
    let fd = try Descriptor(open(dir.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY), dir.path)
    let name = ".persist-" + UUID().uuidString
    let temp = try Descriptor(openat(fd.raw, name, O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY | O_NOFOLLOW, 0o600), name)
    defer { unlinkat(fd.raw, name, 0) }
    try temp.writeAll(data)
    guard renameat(fd.raw, name, fd.raw, url.lastPathComponent) == 0, fsync(fd.raw) == 0 else { throw posixFailure("Cannot save", url.path) }
}
func exclusive<T>(_ root: URL, _ run: () throws -> T) throws -> T {
    try makePrivate(root)
    let lock = try Descriptor(open(root.appendingPathComponent("sync.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600), "sync.lock")
    guard flock(lock.raw, LOCK_EX | LOCK_NB) == 0 else { throw FylSyncError("Another FylSync operation is running. Try again when it finishes.") }
    return try withExtendedLifetime(lock) { try run() }
}
private func isHash(_ s: String) -> Bool {
    s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
private func validateTree(_ paths: Set<String>) throws {
    var mapped = [String:String]()
    for path in paths {
        try validatePath(path)
        var p = ""
        for piece in path.split(separator: "/") {
            if paths.contains(p) { throw FylSyncError("File and folder share the path \(p). Resolve this first.") }
            p = p.isEmpty ? String(piece) : p + "/" + piece
            let key = foldName(p)
            if let other = mapped[key] {
                guard other == p else { throw FylSyncError("Ambiguous case or spelling: \(other) and \(p).") }
            } else { mapped[key] = p }
        }
    }
}
private struct Baseline: Codable {
    let job: UUID
    let left: String
    let right: String
    let files: [String:String]
    let revision: UUID
    // Optional so a pre-0.1.1 local history remains readable. Remember Drive
    // identity independent of name and checksum. A partial listing is not a delete.
    var remoteTokens: [String:String]? = nil
    // A skipped conflict from an interrupted run must survive saving other paths.
    var uncertain: [String]? = nil
    var fast: [String:FastMatch]? = nil
}
private func loadBaseline(_ job: Job, storage: URL, left: String, right: String?) throws -> Baseline? {
    let url = storage.appendingPathComponent(job.id.uuidString + ".state.json")
    var s = stat()
    if lstat(url.path, &s) != 0 {
        if errno == ENOENT { return nil }
        throw posixFailure("Cannot read history for", job.name)
    }
    guard s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 else { throw FylSyncError("Unsafe comparison history.") }
    let state = try JSONDecoder().decode(SignedState.self, from: Data(contentsOf: url))
    let base = state.body
    guard try sha256(encode(base)) == state.checksum, base.job == job.id,
          base.left == left, right == nil || base.right == right, base.files.values.allSatisfy(isHash) else {
        throw FylSyncError("The saved history or a paired folder has changed identity. Review both original folders before setting up a new pair.")
    }
    return base
}
// A restore never authenticates to Drive. Verify the destination Mac's folder
// against the same saved identity used by the comparison engine.
func checkRestoreRoot(_ job: Job, disk: Disk) throws {
    guard !overlaps(disk.path, SyncService.home.resolvingSymlinksInPath().path),
          try loadBaseline(job, storage: SyncService.home, left: disk.identity, right: nil) != nil else {
        throw FylSyncError("The original folder could not be verified. Check the pair or use Show in Finder.")
    }
}
private struct Pending: Codable {
    let job: UUID
    let leftID: String
    let rightID: String
    let previous: UUID?
    let next: UUID
    let before: [String: Before]
    struct Before: Codable {
        let local: Stamp?
        let remote: Stamp?
        let unresolved: Bool
    }
}
private struct SavedPending: Codable {
    let value: Pending
    let checksum: String
}
private struct SignedState: Codable {
    let body: Baseline
    let checksum: String
}
private struct Target: Codable {
    enum Side: String, Codable { case local = "Local", remote = "Remote" }
    let side: Side
    let path: String
    let prior: Stamp?
    let sourceSide: Side?
    let sourcePath: String?
    let source: Stamp?
    var moveFrom: String? = nil
    var moved: Stamp? = nil
}
private struct Log: Codable {
    let start: Date
    let steps: [Target]
    let priorRevision: UUID?
    var phase: String
    var finished: Int
    // Only needed when a stopped run completed out of order. On a crash
    // the preflight intent still protects every possibly affected path.
    var confirmedIndices: [Int]? = nil
    var protectedOnly: Bool? = nil
}
private struct Snapshots {
    let base: Baseline?
    let plan: Plan
    let stopped: Pending?
}
extension Job {
    var diskPaths: [String] { isDrive ? [local] : [local, remote] }
    var wholeDrives: [String] { diskPaths.filter(volumeSlot) }

    // All disk endpoints are pinned together, including the backup subfolder.
    // No implicit re-approval if a different disk later appears at the same path.
    func openDisk(_ path: String, cancelled: @escaping Cancelled) throws -> Disk {
        if wholeDrives.isEmpty && volumePins == nil { return try Disk(path, cancelled: cancelled) }
        guard let pins = volumePins, Set(pins.keys) == Set(diskPaths), let expected = pins[path] else {
            throw FylSyncError("Choose Compare to confirm the external drive for this pair first.")
        }
        let disk = try Disk(path, allowVolume: true, cancelled: cancelled)
        guard disk.identity == expected else {
            throw FylSyncError("The drive or folder at \(path) has changed. Reconnect the original or create a new pair for the replacement.")
        }
        return disk
    }
}

struct VolumeReview: Identifiable {
    let job: Job
    var id: UUID { job.id }
    private let pins: [String:String]

    init(_ job: Job) throws {
        guard !job.wholeDrives.isEmpty, job.volumePins == nil else {
            throw FylSyncError("This pair doesn’t need drive confirmation.")
        }
        try SyncService.checkLocation(job)
        var captured = [String:String]()
        for path in job.diskPaths {
            let disk = try Disk(path, allowVolume: true, cancelled: { false })
            guard !overlaps(disk.path, SyncService.home.resolvingSymlinksInPath().path),
                  !captured.keys.contains(where: { overlaps($0, disk.path) }),
                  !captured.values.contains(disk.identity) else {
                throw FylSyncError("Choose separate folders outside FylSync’s app data. Neither can contain the other.")
            }
            captured[path] = disk.identity
        }
        self.job = job
        pins = captured
    }

    func confirmed() throws -> Job {
        var pair = job
        pair.volumePins = pins
        for path in pair.diskPaths { _ = try pair.openDisk(path, cancelled: { false }) }
        return pair
    }
}

enum SyncService {
    static var home: URL {
        #if FYLSYNC_TESTS
        return URL(fileURLWithPath: ProcessInfo.processInfo.environment["FYLSYNC_TEST_HOME"]!, isDirectory: true).standardizedFileURL
        #else
        return fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FylSync", isDirectory: true)
        #endif
    }
    static func vault(for job: Job) -> URL {
        let root = job.settings.vaultLocation.map {
            URL(fileURLWithPath: $0.path, isDirectory: true).appendingPathComponent("FylSync Vault", isDirectory: true)
        } ?? home.appendingPathComponent("Recovery", isDirectory: true)
        return root.appendingPathComponent(job.id.uuidString, isDirectory: true)
    }

    static func location(_ url: URL) throws -> VaultLocation {
        guard url.isFileURL else { throw FylSyncError("Choose a local folder.") }
        let disk = try Disk(url.path, cancelled: { false })
        return VaultLocation(path: disk.path, identity: disk.identity)
    }

    // Before the first account-aware release, the exact Drive account was
    // already recorded in both the signed baseline and any pending sync.
    static func recordedAccount(_ job: Job, storage: URL = home) throws -> String? {
        guard job.isDrive else { return nil }
        let folder = try GoogleDrive.folderID(from: job.remote)
        var ids = Set<String>()
        for suffix in [".state.json", ".pending.json"] {
            let url = storage.appendingPathComponent(job.id.uuidString + suffix)
            var st = stat()
            if lstat(url.path, &st) != 0 && errno == ENOENT { continue }
            guard st.st_mode & S_IFMT == S_IFREG && st.st_nlink == 1 else { throw DriveLogin.unavailable }
            let bytes = try Data(contentsOf: url)
            let right: String
            if suffix == ".state.json" {
                let state = try JSONDecoder().decode(SignedState.self, from: bytes)
                guard state.body.job == job.id, try sha256(encode(state.body)) == state.checksum else { throw DriveLogin.unavailable }
                right = state.body.right
            } else {
                let pending = try JSONDecoder().decode(SavedPending.self, from: bytes)
                guard pending.value.job == job.id, try sha256(encode(pending.value)) == pending.checksum else { throw DriveLogin.unavailable }
                right = pending.value.rightID
            }
            let parts = right.components(separatedBy: ":")
            guard parts.count == 3, parts[0] == "drive", parts[2] == folder, DriveLogin.valid(parts[1]) else { throw DriveLogin.unavailable }
            ids.insert(parts[1])
        }
        guard ids.count <= 1 else { throw DriveLogin.unavailable }
        return ids.first
    }

    static func checkSeparation(_ jobs: [Job]) throws {
        let roots = jobs.flatMap(\.diskPaths)
        for location in jobs.compactMap({ $0.settings.vaultLocation }) {
            guard !overlaps(location.path, home.resolvingSymlinksInPath().path),
                  !roots.contains(where: { overlaps(location.path, URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path) }) else {
                throw FylSyncError("Choose a dedicated vault folder separate from every synced folder and FylSync’s app data.")
            }
        }
    }

    static func checkLocation(_ job: Job) throws {
        try job.settings.validate()
        guard let saved = job.settings.vaultLocation else { return }
        try checkSeparation([job])
        guard (try? location(URL(fileURLWithPath: saved.path))) == saved else {
            throw FylSyncError("The selected vault folder is missing or has changed. Reconnect the original disk or choose another location in Sync Settings.")
        }
    }
    // No exclusive() here: a compatibility check must not create a state
    // directory, acquire a writable lock, stage files or persist approval.
    static func compatibility(_ job: Job, progress: @escaping Report, cancelled: @escaping Cancelled) throws -> CompatibilityReport {
        guard !cancelled() else { throw CancellationError() }
        let checked = job.volumePins == nil && !job.wholeDrives.isEmpty ? try VolumeReview(job).confirmed() : job
        let (local, remote) = try openPair(checked, cancelled)
        return try Session(checked, local, remote, progress, cancelled).compatibility()
    }

    static func compare(_ job: Job, progress: @escaping Report, cancelled: @escaping Cancelled,
                        scanning: @escaping ScanCallback = { _ in }) throws -> Plan {
        try exclusive(home) {
            let (local, remote) = try openPair(job, cancelled)
            return try Session(job, local, remote, progress, cancelled, scanning: scanning).inspect().plan
        }
    }
    static func apply(_ plan: Plan, resolutions: [String: Resolution], progress: @escaping Report, cancelled: @escaping Cancelled,
                      statistics: @escaping (TransferStats) -> Void = { _ in },
                      scanning: @escaping ScanCallback = { _ in }) throws -> URL {
        try exclusive(home) {
            let (local, remote) = try openPair(plan.job, cancelled)
            return try Session(plan.job, local, remote, progress, cancelled, scanning: scanning).execute(plan, resolutions, statistics: statistics)
        }
    }
    private static func openPair(_ j: Job, _ cancelled: @escaping Cancelled) throws -> (Endpoint,Endpoint) {
        try checkLocation(j)
        let a = try j.openDisk(j.local, cancelled: cancelled)
        let appRoot = home.resolvingSymlinksInPath().path
        guard !overlaps(a.path, appRoot) else { throw FylSyncError("Choose a folder separate from FylSync’s data.") }
        if j.isDrive {
            guard let id = j.driveAccountID else { throw DriveLogin.unavailable }
            return (a, try GoogleDrive(folder: j.remote, accountID: id, cancelled: cancelled))
        }
        let b = try j.openDisk(j.remote, cancelled: cancelled)
        guard !overlaps(a.path, b.path), !overlaps(b.path, appRoot), a.identity != b.identity else {
            throw FylSyncError("Choose two separate folders. Neither can contain the other or FylSync’s data.")
        }
        return (a,b)
    }
}

struct Session {
    private let job: Job
    private let a: Endpoint
    private let b: Endpoint
    private let progress: Report
    private let scanning: ScanCallback
    private let cancelled: Cancelled
    private let storage: URL
    private let exclusions: Exclusions
    private var pendingURL: URL { storage.appendingPathComponent(job.id.uuidString + ".pending.json") }
    private var stateURL: URL { storage.appendingPathComponent(job.id.uuidString + ".state.json") }
    init(_ j: Job, _ left: Endpoint, _ right: Endpoint, _ progress: @escaping Report, _ cancelled: @escaping Cancelled,
         storage: URL = SyncService.home, scanning: @escaping ScanCallback = { _ in }) {
        self.scanning = scanning
        self.storage = storage
        let exclusions = Exclusions(j.settings)
        self.exclusions = exclusions
        (left as? Disk)?.excludes = exclusions.excludes
        (right as? Disk)?.excludes = exclusions.excludes
        (right as? GoogleDrive)?.excludes = exclusions.excludes
        (right as? GoogleDrive)?.onTransfer = progress
        job = j; a = left; b = right; self.progress = progress; self.cancelled = cancelled
    }
    private func checkpoint() throws { if cancelled() { throw CancellationError() } }
    private func baseline() throws -> Baseline? {
        try loadBaseline(job, storage: storage, left: a.identity, right: b.identity)
    }
    private func pending(_ baseline: Baseline?) throws -> Pending? {
        var st = stat()
        if lstat(pendingURL.path, &st) != 0 {
            if errno == ENOENT { return nil }
            throw posixFailure("Cannot read the previous run for", job.name)
        }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else {
            throw FylSyncError("Unsafe record of a previous sync.")
        }
        let box = try JSONDecoder().decode(SavedPending.self, from: Data(contentsOf: pendingURL))
        let entry = box.value
        guard try sha256(encode(entry)) == box.checksum, entry.job == job.id,
              entry.leftID == a.identity && entry.rightID == b.identity else {
            throw FylSyncError("Sync recovery record or folder identity changed. Check saved originals before proceeding.")
        }
        // The baseline rename is the commit point. A crash during cleanup
        // after this point cannot turn a successful sync into a second apply.
        if baseline?.revision == entry.next { return nil }
        guard baseline?.revision == entry.previous else {
            throw FylSyncError("Unexpected sync history. Check the version vault before continuing.")
        }
        return entry
    }
    private func confirmMissingDriveFile(_ path: String, _ base: Baseline?, _ right: [String:Stamp]) throws {
        guard job.isDrive else { return }
        guard let drive = b as? GoogleDrive, let token = base?.remoteTokens?[path], let digest = base?.files[path] else {
            throw FylSyncError("No saved Drive identity for \(path). Stopped to protect the local copy. Review the original folder and its sharing permissions.")
        }
        try drive.verifyDisappearance(of: path, previousToken: token, previousDigest: digest, current: right)
    }
    // Only the background worker writes this value. The caller always joins
    // before reading it, including when the Drive request throws.
    private final class LocalScan: @unchecked Sendable {
        private let lock = NSLock()
        private var aborted = false
        func abort() { lock.withLock { aborted = true } }
        func stopped() -> Bool { lock.withLock { aborted } }
        var result: Result<[String:Stamp],Error>?
    }

    private var parallelDriveScan: Bool { job.isDrive && a is Disk && b is GoogleDrive }

    private func scanPair(_ leftInfo: ScanInventory, _ rightInfo: ScanInventory, verifying: Bool) throws -> ([String:Stamp], [String:Stamp]) {
        let local = verifying ? "Verifying local files" : "Checking this Mac"
        let remote = verifying ? "Verifying the second folder" : "Checking the second folder"
        guard parallelDriveScan, let localDisk = a as? Disk, !leftInfo.metadataOnly else {
            return try (scan(a, local, leftInfo), scan(b, job.isDrive ? "Checking Google Drive" : remote, rightInfo))
        }
        try checkpoint()
        progress(local, 0, 0)
        let task = LocalScan()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            task.result = Result {
                _ = try self.validatedScan(self.a, local, leftInfo, stopped: task.stopped)
                var files = leftInfo.prepare(matched: [:])
                try leftInfo.hashFiles(localDisk, into: &files, matched: [:],
                                       stopped: { task.stopped() || self.cancelled() })
                return files
            }
        }
        // ScanMeter serializes simultaneous local and Drive reports.
        let right = Result { try scan(b, verifying ? "Verifying Google Drive" : "Checking Google Drive", rightInfo) }
        if case .failure = right { task.abort() }
        group.wait()
        try checkpoint()
        let remoteFiles = try right.get()
        guard let left = task.result else { throw FylSyncError("Local scan did not finish.") }
        return try (left.get(), remoteFiles)
    }

    private func scan(_ endpoint: Endpoint, _ title: String, _ inventory: ScanInventory) throws -> [String:Stamp] {
        try checkpoint()
        progress(title,0,0)
        return try validatedScan(endpoint, title, inventory)
    }
    private func validatedScan(_ endpoint: Endpoint, _ title: String, _ inventory: ScanInventory,
                               stopped: () -> Bool = { false }) throws -> [String:Stamp] {
        let files: [String:Stamp]
        if let disk = endpoint as? Disk { files = try disk.scan(stopped: stopped, inventory: inventory) }
        else if let drive = endpoint as? GoogleDrive { files = try drive.scan(inventory: inventory) }
        else {
            guard !inventory.metadataOnly else { throw FylSyncError("This endpoint cannot inspect metadata.") }
            files = try endpoint.scan()
            for path in files.keys { inventory.record(path, directory: false) }
        }
        guard files.values.allSatisfy({ isHash($0.digest) && !$0.token.isEmpty && $0.size >= 0 }) else {
            throw FylSyncError("Invalid or incomplete file metadata in \(title).")
        }
        inventory.meter?.listed(inventory.side)
        return files
    }

    private func scanMeter(verifying: Bool = false) -> ScanMeter {
        let history = try? ScanHistory(job, left: a.identity, right: b.identity, in: storage)
        return ScanMeter(verifying: verifying, history: history, report: scanning)
    }

    private func scanResults(history: [String:String], fastHistory: [String:FastMatch],
                             force: Set<String> = [], meter: ScanMeter?, verifying: Bool = false)
        throws -> (left: [String:Stamp], right: [String:Stamp], report: CompatibilityReport,
                   protected: ProtectedPaths, matched: [String:FastMatch]) {
        let metadataOnly = meter == nil
        let l = ScanInventory(.left, metadataOnly: metadataOnly, progress: progress)
        let r = ScanInventory(.right, metadataOnly: metadataOnly, progress: progress)
        let useCache = !metadataOnly && job.comparisonMode != .full
        let cache = useCache ? ChecksumCache.load(job.id, left: a.identity, right: b.identity, in: storage) : nil
        if !metadataOnly {
            l.meter = meter
            r.meter = meter
            l.cached = cache?.left ?? [:]
            r.cached = cache?.right ?? [:]
            for path in force { l.cached[path] = nil; r.cached[path] = nil }
        }
        meter?.start(expectHashing: job.comparisonMode == .full ||
            (job.comparisonMode == .cached && cache == nil), baselineCount: history.count + fastHistory.count)
        var (left, right) = try scanPair(l, r, verifying: verifying)
        try checkpoint()
        var matched = [String:FastMatch]()
        if !metadataOnly && !parallelDriveScan {
            // A fast match must never suppress a verified difference or
            // replace a previously verified history entry with an assumption.
            if job.comparisonMode == .fast, a is Disk, b is Disk {
                for (path, entry) in l.entries {
                    guard let other = r.entries[path], entry.matches(other),
                          history[path] == nil, !force.contains(path),
                          l.cached[path] == nil, r.cached[path] == nil else { continue }
                    let pair = FastMatch(left: entry.token, right: other.token)
                    if let prior = fastHistory[path], prior != pair { continue }
                    matched[path] = pair
                }
            }
            if a is Disk { left = l.prepare(matched: matched) }
            if b is Disk { right = r.prepare(matched: matched) }
            if let disk = a as? Disk { try l.hashFiles(disk, into: &left, matched: matched, stopped: cancelled) }
            if let disk = b as? Disk { try r.hashFiles(disk, into: &right, matched: matched, stopped: cancelled) }
        }
        try checkpoint()
        if !metadataOnly {
            try (a as? Disk)?.checkRoot()
            try (b as? Disk)?.checkRoot()
            meter?.checking()
            guard left.values.allSatisfy({ isHash($0.digest) }), right.values.allSatisfy({ isHash($0.digest) }) else {
                throw FylSyncError("Invalid comparison checksum. Compare again.")
            }
        }
        let report = CompatibilityReport(l, r, history: history, fastHistory: fastHistory)
        let protected = ProtectedPaths(report.issues)
        try checkpoint()
        if !metadataOnly {
            var updated = ChecksumCache(job: job.id, leftID: a.identity, rightID: b.identity)
            if a is Disk { updated.left = left.filter { l.entries[$0.key]?.cacheable == true } }
            if b is Disk { updated.right = right.filter { r.entries[$0.key]?.cacheable == true } }
            if b is GoogleDrive { updated.right = right }
            if updated != cache { updated.save(in: storage) }
        }
        try checkpoint()
        return (left.filter { !protected.contains($0.key) }, right.filter { !protected.contains($0.key) },
                report, protected, matched.filter { !protected.contains($0.key) })
    }

    private func fastHistory(_ base: Baseline?) -> [String:FastMatch] {
        (base?.fast ?? [:]).filter { !exclusions.excludesSavedPath($0.key) }
    }

    private func history(_ base: Baseline?) -> [String:String] {
        (base?.files ?? [:]).filter { !exclusions.excludesSavedPath($0.key) }
    }

    func compatibility() throws -> CompatibilityReport {
        try validatePair()
        let base = try baseline()
        _ = try pending(base)
        return try scanResults(history: history(base), fastHistory: fastHistory(base), meter: nil).report
    }

    private func validatePair() throws {
        try checkpoint()
        guard !a.identity.isEmpty, !b.identity.isEmpty, a.identity != b.identity else { throw FylSyncError("The two folders must have separate identities.") }
        try job.settings.validate()
        if let id = job.driveAccountID {
            guard job.isDrive, b.identity == "drive:" + id + ":" + (try GoogleDrive.folderID(from: job.remote)) else {
                throw DriveLogin.unavailable
            }
        }
    }
    func compare() throws -> Plan { try inspect().plan }
    fileprivate func inspect() throws -> Snapshots {
        try validatePair()
        let base = try baseline()
        let previous = history(base)
        let uncertain = Set(base?.uncertain ?? [])
        let stopped = try pending(base)
        let quick = fastHistory(base)
        let force = uncertain.union(stopped?.before.keys.map { $0 } ?? [])
        let meter = scanMeter()
        defer { scanning(nil) }
        let (left, right, report, protected, matched) = try scanResults(history: previous, fastHistory: quick,
                                                                       force: force, meter: meter)
        var old = previous.filter { !protected.contains($0.key) }
        // An unchanged side can identify the original content after a
        // metadata-only agreement. If neither side is known, ask for review.
        var unproven = Set<String>()
        for (path, prior) in quick where matched[path] == nil && !protected.contains(path) {
            let l = left[path], r = right[path]
            if l?.digest == r?.digest { continue }
            if job.comparisonMode == .fast, l?.token == prior.left, r?.token != prior.right {
                old[path] = l?.digest
            } else if job.comparisonMode == .fast, r?.token == prior.right, l?.token != prior.left {
                old[path] = r?.digest
            } else { unproven.insert(path) }
        }
        try checkpoint()
        progress("Comparing file content",0,0)
        let all = Set(old.keys).union(left.keys).union(right.keys)
        let paths = matched.count + all.count
        meter.comparing(matched.count, of: paths)
        try validateTree(all)
        let operations = try fylsyncTreePlan(old, left, right)
        guard Set(operations.keys) == all else { throw FylSyncError("The comparison returned incomplete results. Nothing was applied.") }
        var changes = [Change]()
        var ignored = 0
        for (index, path) in all.sorted().enumerated() {
            if index.isMultiple(of: 128) {
                try checkpoint()
                if index > 0 { meter.comparing(matched.count + index, of: paths) }
            }
            let l = left[path]?.digest, r = right[path]?.digest, v = old[path]
            // Independently check every C++ decision. No operation is inferred from a missing row.
            var action: Action
            if job.isDrive && l != nil && r == nil && v != nil {
                try confirmMissingDriveFile(path,base,right)
            }
            switch operations[path] {
            case 0 where l == r: continue
            case 1 where l != nil && l != r && v == r: action = .upload
            case 2 where r != nil && r != l && v == l: action = .download
            case 3 where r == nil && l != nil && v == l: action = .deleteLocal
            case 4 where l == nil && r != nil && v == r: action = .deleteRemote
            case 5 where l != r && l != v && r != v: action = .conflict
            default: throw FylSyncError("Ambiguous comparison at \(path). No changes were made.")
            }
            guard let proposed = job.settings.action(action, left: l != nil, right: r != nil) else {
                ignored += 1
                continue
            }
            action = uncertain.contains(path) || unproven.contains(path) ? .conflict : proposed
            if let before = stopped?.before[path], before.unresolved ||
               before.local != left[path] || before.remote != right[path] {
                // A writer may have reverted a previous partial write to the
                // baseline content. A digest-only comparison would overwrite
                // their newer decision. Never silently choose a winner.
                action = .conflict
            }
            changes.append(Change(path: path, action: action, local: left[path], remote: right[path]))
        }
        if !all.isEmpty { meter.comparing(paths, of: paths) }
        meter.finishing()
        try checkpoint()
        // Require a verified previous content hash for move detection.
        changes = coalesceMoves(changes, baseline: old.filter { quick[$0.key] == nil }, left: left, right: right,
                                driveTokens: base?.remoteTokens, isDrive: job.isDrive)
        let id = try sha256(encode([job.id.uuidString, a.identity, b.identity, base?.revision.uuidString ?? "first",
                                    stopped?.next.uuidString ?? "clean", sha256(encode(job.settings))]))
        let refresh = all.contains { p in
            guard left[p]?.digest == right[p]?.digest else { return false }
            return old[p] != left[p]?.digest || (job.isDrive && base?.remoteTokens?[p] != right[p]?.token)
        }
        let newMatches = matched.contains { quick[$0.key] != $0.value }
        let cleared = quick.keys.contains { !protected.contains($0) && matched[$0] == nil && left[$0] == nil && right[$0] == nil }
        let initial = base == nil || (changes.isEmpty && (stopped != nil || refresh || newMatches || cleared))
        try checkpoint()
        meter.finish()
        return Snapshots(base: base, plan: Plan(job: job, changes: changes, local: left, remote: right,
                                               token: id, initial: initial, fastMatches: matched, interrupted: stopped != nil,
                                               ignoredCount: ignored, issues: report.issues, driveName: (b as? GoogleDrive)?.projectTitle), stopped: stopped)
    }
    private func targets(_ plan: Plan, _ choices: [String:Resolution]) throws -> [Target] {
        var list: [Target] = []
        var names = Set(plan.local.keys).union(plan.remote.keys).union(plan.fastMatches.keys)
        var taken = Set(names.map(foldName))
        let protected = ProtectedPaths(plan.issues)
        for change in plan.selectedChanges {
            let p = change.path, l = change.local, r = change.remote
            if let from = change.moveFrom, let previous = change.moved {
                let toLocal = change.action == .download
                // A Drive-side rename reuses the identical local original for
                // recovery. A local rename already has the old file on disk.
                let side: Target.Side = toLocal ? .local : .remote
                let localCopy = job.isDrive && !toLocal
                list.append(Target(side: side, path: p, prior: nil, sourceSide: localCopy ? .local : side,
                                   sourcePath: localCopy ? p : from, source: localCopy ? l : previous,
                                   moveFrom: from, moved: previous))
                continue
            }
            let toRight = Target(side: .remote, path: p, prior: r, sourceSide: l == nil ? nil : .local, sourcePath: l == nil ? nil : p, source: l)
            let toLeft = Target(side: .local, path: p, prior: l, sourceSide: r == nil ? nil : .remote, sourcePath: r == nil ? nil : p, source: r)
            switch change.action {
            case .upload, .deleteRemote: list.append(toRight)
            case .download, .deleteLocal: list.append(toLeft)
            case .conflict:
                switch change.resolution(in: job, overrides: choices) {
                case .keepLocal: list.append(toRight)
                case .keepRemote: list.append(toLeft)
                case .keepBoth:
                    if l == nil { list.append(toLeft); continue }
                    guard let r else { list.append(toRight); continue }
                    let ns = p as NSString, ext = ns.pathExtension
                    var suffix = 0, sibling: String
                    repeat {
                        suffix += 1
                        let label = " (Remote " + r.digest.prefix(8) + (suffix == 1 ? "" : "-\(suffix)") + ")"
                        sibling = ns.deletingPathExtension + label + (ext.isEmpty ? "" : "." + ext)
                    } while taken.contains(foldName(sibling))
                    try validatePath(sibling)
                    guard !protected.contains(sibling), !exclusions.excludes(sibling,false) else {
                        throw FylSyncError("The Keep Both filename is excluded. Change the filter or conflict decision first.")
                    }
                    names.insert(sibling); taken.insert(foldName(sibling))
                    for side: Target.Side in [.local, .remote] {
                        list.append(Target(side: side, path: sibling, prior: nil, sourceSide: .remote, sourcePath: p, source: r))
                    }
                    list.append(toRight)
                }
            }
        }
        try validateTree(names)
        // Create both copies before replacing anything. Delete only after all transfers.
        func order(_ t: Target) -> Int { t.source == nil ? 2 : t.prior == nil ? 0 : 1 }
        return list.sorted { order($0) < order($1) }
    }
    func execute(_ preview: Plan, _ choices: [String:Resolution],
                 statistics: @escaping (TransferStats) -> Void = { _ in }) throws -> URL {
        let snap = try inspect(), plan = snap.plan
        guard preview.job == job, preview.driveName == plan.driveName, preview.token == plan.token, preview.local == plan.local, preview.remote == plan.remote,
              preview.fastMatches == plan.fastMatches, preview.changes == plan.changes, preview.issues == plan.issues, preview.initial == plan.initial, preview.interrupted == plan.interrupted else {
            throw FylSyncError("Files or history changed after review. Compare again before syncing.")
        }
        guard preview.ignoredCount == plan.ignoredCount,
              preview.skipped.isSubset(of: Set(plan.changes.map(\.path))),
              plan.changes.isEmpty || !preview.selectedChanges.isEmpty else {
            throw FylSyncError("Choose at least one reviewed change before syncing.")
        }
        let selected = preview.selectedChanges
        let steps = try targets(preview, choices)
        var originals: [(Target.Side,String,Stamp)] = []
        var total: Int64 = 0
        func count(_ bytes: Int64) throws {
            let (sum, overflow) = total.addingReportingOverflow(bytes)
            guard !overflow else { throw FylSyncError("Transfer total is too large. Choose fewer files.") }
            total = sum
        }
        for c in selected {
            if let move = c.moveFrom, let prior = c.moved {
                if c.action == .download { originals.append((.local,move,prior)) }
                else if job.isDrive, let local = c.local { originals.append((.local,c.path,local)) }
                else { originals.append((.remote,move,prior)) }
            } else {
                if let local = c.local { originals.append((.local,c.path,local)) }
                if let remote = c.remote {
                    originals.append((.remote,c.path,remote))
                    if job.isDrive { try count(remote.size) }
                }
            }
        }
        for t in steps where t.moveFrom == nil && (!job.isDrive || t.side == .remote) {
            if let source = t.source { try count(source.size) }
        }
        let meter = TransferMeter(total: total, report: statistics)
        let drive = b as? GoogleDrive
        let disks = [a,b].compactMap { $0 as? Disk }
        defer {
            drive?.onBlock = nil
            for d in disks { d.onChunk = nil }
        }
        try SyncService.checkLocation(job)
        let store = job.settings.vaultLocation == nil
            ? storage.appendingPathComponent("Recovery/\(job.id.uuidString)", isDirectory: true)
            : SyncService.vault(for: job)
        let mode = job.settings.historyMode
        let protected = Set(steps.compactMap { step in
            step.prior == nil ? nil : step.side.rawValue + "/" + step.path
        })
        let retain = mode == .full || (mode == .protect && !protected.isEmpty)
        let temporary = originals.compactMap { side, path, stamp -> (String, Stamp)? in
            let key = side.rawValue + "/" + path
            return mode == .full || (mode == .protect && protected.contains(key)) ? nil : (key, stamp)
        }
        let run = store.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(12))", isDirectory: true)
        let boundary = job.settings.vaultLocation?.path
        if boundary != nil { try makePrivate(store.deletingLastPathComponent(), within: boundary) }
        try makePrivate(store, within: boundary)
        try SyncService.checkLocation(job)
        guard mkdir(run.path, 0o700) == 0 else { throw posixFailure("Cannot create recovery folder", run.path) }
        let stagedRun = try TemporaryCopies(run: run)
        let journal = run.appendingPathComponent("Review.json")
        var log = Log(start: Date(), steps: steps, priorRevision: snap.base?.revision, phase: "Preparing recovery copies", finished: 0)
        try persist(encode(log), journal)
        var completed = IndexSet()
        func copyPath(_ side: Target.Side, _ path: String) -> URL { run.appendingPathComponent(side.rawValue, isDirectory: true).appendingPathComponent(path) }
        func origin(_ side: Target.Side) -> Endpoint { side == .local ? a : b }
        let cache = storage.appendingPathComponent("Transfers/\(job.id.uuidString)", isDirectory: true)
        // Google publishes a verified .part with an atomic rename. Keep downloads
        // on the staging volume, but leave upload session credentials on this Mac.
        let downloads = job.settings.vaultLocation == nil ? cache :
            store.deletingLastPathComponent().appendingPathComponent("Downloads/" + job.id.uuidString, isDirectory: true)
        if job.isDrive {
            try makePrivate(cache)
            if originals.contains(where: { $0.0 == .remote }) { try makePrivate(downloads, within: boundary) }
        }
        do {
            // Capture every original (both sides of conflicts) before the first write.
            var cursor = 0
            var captured = 0
            while cursor < originals.count {
                var end = cursor + 1
                if drive?.allowsParallelTransfers == true, originals[cursor].0 == .remote {
                    while end < originals.count, originals[end].0 == .remote { end += 1 }
                }
                try TransferPool.run(cursor..<end, drive: drive, starting: { i in
                    try checkpoint()
                    progress("Saving originals · \(finderPath(originals[i].1))", captured, originals.count)
                }, perform: { i, worker, lane in
                    let (side, path, stamp) = originals[i]
                    let url = copyPath(side, path)
                    try makePrivate(url.deletingLastPathComponent(), within: run.path)
                    if side == .remote, let worker {
                        meter.begin(path, "Downloading", stamp.size, lane: lane)
                        worker.onBlock = { meter.block($0, $1, lane: lane) }
                        defer { worker.onBlock = nil }
                        try worker.capture(path, expected: stamp, stage: url, cache: downloads)
                        meter.end(lane: lane)
                    } else {
                        try origin(side).capture(path, expected: stamp, stage: url, cache: side == .remote ? downloads : cache)
                    }
                }, confirmed: { _ in captured += 1 })
                cursor = end
            }
            try SyncService.checkLocation(job)
            try stagedRun.remember(temporary)
            if !steps.isEmpty {
                // The network read phase may have been long. Revalidate before mutation.
                let current = try inspect().plan
                guard current.local == plan.local, current.remote == plan.remote, current.fastMatches == plan.fastMatches,
                      current.issues == plan.issues, current.token == plan.token else {
                    throw FylSyncError("A file changed while saving originals. Compare again.")
                }
            }
            var left = plan.local.mapValues(\.digest), right = plan.remote.mapValues(\.digest)
            log.phase = "Applying"
            try persist(encode(log), journal)
            // Publish an intent before issuing any mutation. On a crash the
            // subsequent comparison cannot mistake an uncertain path for a
            // simple one-sided edit, including on failure of a second attempt.
            let revision = UUID()
            let unresolved = Set(selected.filter { $0.action == .conflict }.map(\.path))
            let affected = Set(steps.map(\.path) + steps.compactMap(\.moveFrom))
            var before = snap.stopped?.before ?? [:]
            for path in affected {
                before[path] = Pending.Before(local: plan.local[path], remote: plan.remote[path],
                                              unresolved: unresolved.contains(path))
            }
            let intent = Pending(job:job.id, leftID:a.identity, rightID:b.identity, previous:snap.base?.revision,
                                 next:revision, before:before)
            try checkpoint()
            try persist(encode(SavedPending(value:intent,checksum:sha256(encode(intent)))), pendingURL)
            func apply(_ step: Target, _ worker: GoogleDrive?, _ lane: Int) throws {
                func endpoint(_ side: Target.Side) -> Endpoint {
                    if side == .remote, let worker { return worker }
                    return origin(side)
                }
                let dest = endpoint(step.side)
                let priorCopy = try step.prior.map {
                    try StagedFile(copyPath(step.side, step.path), stamp: $0, cancelled: cancelled)
                }
                try checkpoint()
                if let from = step.moveFrom, let prior = step.moved,
                   let sourcePath = step.sourcePath, let side = step.sourceSide, let stamp = step.source {
                    let saved = try StagedFile(copyPath(side, sourcePath), stamp: stamp, cancelled: cancelled)
                    let counterpart = step.side == .local ? b : a
                    guard let new = (step.side == .local ? plan.remote : plan.local)[step.path],
                          new.digest == prior.digest, new.size == prior.size else {
                        throw FylSyncError("Missing reviewed move source.")
                    }
                    func checkMove() throws {
                        if let disk = counterpart as? Disk {
                            try disk.requireAbsent(from)
                            try disk.requireCurrent(step.path, expected: new)
                        } else if let cloud = counterpart as? GoogleDrive {
                            try confirmMissingDriveFile(from,snap.base,plan.remote)
                            try cloud.requireCurrent(step.path,expected:new)
                        }
                        try saved.check()
                        try checkpoint()
                    }
                    try checkMove()
                    let result: Stamp
                    if let disk = dest as? Disk {
                        result = try disk.move(from,to:step.path,expected:prior,recheck:checkMove)
                    } else if let cloud = dest as? GoogleDrive {
                        result = try cloud.move(from,to:step.path,expected:prior,recheck:checkMove)
                    } else { throw FylSyncError("Endpoint cannot move this file.") }
                    guard result.digest == prior.digest, result.size == prior.size else { throw FylSyncError("Moved file changed.") }
                    if step.side == .local { left[from] = nil } else { right[from] = nil }
                } else {
                    try fylsyncExecute(toLeft: step.side == .local, hasSource: step.source != nil, hasPrior: step.prior != nil, copy: {
                        guard let stamp = step.source, let from = step.sourceSide, let path = step.sourcePath else {
                            throw FylSyncError("Missing source in reviewed operation.")
                        }
                        try autoreleasepool {
                            let url = copyPath(from, path)
                            let staged = try StagedFile(url, stamp: stamp, cancelled: cancelled)
                            let source = endpoint(from)
                            func current() throws {
                                if let disk = source as? Disk { try disk.requireCurrent(path,expected:stamp) }
                                if let drive = source as? GoogleDrive { try drive.requireCurrent(path,expected:stamp) }
                                try priorCopy?.check()
                                try staged.check()
                                try checkpoint()
                            }
                            try current()
                            if let cloud = dest as? GoogleDrive {
                                meter.begin(step.path, "Uploading", stamp.size, lane: lane)
                                cloud.onBlock = { meter.block($0, $1, lane: lane) }
                            } else if !job.isDrive, let disk = dest as? Disk {
                                meter.begin(step.path, "Copying", stamp.size)
                                disk.onChunk = meter.add
                            }
                            defer {
                                worker?.onBlock = nil
                                if !job.isDrive { (dest as? Disk)?.onChunk = nil }
                            }
                            let wrote = try dest.install(staged, to: step.path, expected: step.prior, cache: cache, recheck: current)
                            meter.end(lane: lane)
                            guard wrote.digest == stamp.digest, wrote.size == stamp.size else { throw FylSyncError("Write verification failed at \(step.path).") }
                            if let disk = dest as? Disk { try disk.compareToStage(step.path, expected: wrote, stage: url) }
                        }
                    }, remove: {
                        guard let prior = step.prior, step.source == nil, step.sourceSide == nil,
                              step.sourcePath == nil else { throw FylSyncError("Invalid delete request.") }
                        func stillMissing() throws {
                            if step.side == .local && job.isDrive {
                                if snap.base?.files[step.path] != nil {
                                    try confirmMissingDriveFile(step.path,snap.base,plan.remote)
                                } else if let drive {
                                    // A reviewed reverse mirror or explicit choice can remove a
                                    // local-only file that has never existed in Drive.
                                    try drive.requireAbsent(step.path)
                                } else { throw FylSyncError("Drive unavailable for removal check.") }
                            } else if let disk = (step.side == .local ? b : a) as? Disk {
                                try disk.requireAbsent(step.path)
                            }
                            try priorCopy?.check()
                            try checkpoint()
                        }
                        try stillMissing()
                        if let disk = dest as? Disk {
                            try disk.remove(step.path, expected: prior, recheck: stillMissing)
                        } else {
                            try dest.remove(step.path, expected: prior)
                        }
                    })
                }
            }

            // Only plain creates on opposite endpoints can run together.
            // Keep conflict decisions, folder creation, moves, overwrites and
            // deletes in the engine's original order, with a join at each boundary.
            func independent(_ t: Target) -> Bool {
                guard let drive, drive.allowsParallelTransfers, a is Disk,
                      t.moveFrom == nil, t.prior == nil, t.source != nil,
                      t.sourcePath == t.path, !unresolved.contains(t.path) else { return false }
                if t.side == .local { return t.sourceSide == .remote }
                return t.sourceSide == .local && drive.hasPinnedParent(t.path)
            }
            cursor = 0
            while cursor < steps.count {
                var end = cursor + 1
                if independent(steps[cursor]) {
                    while end < steps.count, steps[end].side == steps[cursor].side,
                          independent(steps[end]) { end += 1 }
                }
                try TransferPool.run(cursor..<end, drive: drive, starting: { i in
                    try checkpoint()
                    progress("Applying · \(finderPath(steps[i].path))", log.finished, steps.count)
                }, perform: { i, worker, lane in
                    try apply(steps[i], worker, lane)
                }, confirmed: { i in
                    let step = steps[i]
                    if step.side == .local { left[step.path] = step.source?.digest }
                    else { right[step.path] = step.source?.digest }
                    completed.insert(i)
                    log.finished += 1
                    if log.finished % 100 == 0 {
                        try persist(Data(String(log.finished).utf8),run.appendingPathComponent("LastCheckpoint.txt"))
                    }
                })
                cursor = end
            }
            let verification = scanMeter(verifying: true)
            defer { scanning(nil) }
            let (l, r, finalReport, protected, matched) = try scanResults(history: history(snap.base),
                fastHistory: fastHistory(snap.base), force: affected.union(before.keys), meter: verification, verifying: true)
            guard matched == plan.fastMatches, finalReport.issues == plan.issues, affected.allSatisfy({ left[$0] == right[$0] }), l.mapValues(\.digest) == left, r.mapValues(\.digest) == right else {
                throw FylSyncError("Final verification found a difference. Compare again before continuing.")
            }
            try checkpoint()
            verification.finishing()
            guard try baseline()?.revision == snap.base?.revision else { throw FylSyncError("History changed during sync.") }
            guard try pending(snap.base)?.next == revision else { throw FylSyncError("The recovery record changed during sync.") }
            // Never turn an unchecked, filtered or policy-skipped difference
            // into an agreement. Only advance paths proven equal on both sides.
            var files = snap.base?.files ?? [:]
            var fast = snap.base?.fast ?? [:]
            var tokens = snap.base?.remoteTokens ?? [:]
            var uncertain = Set(snap.base?.uncertain ?? [])
            let observed = Set(files.keys).union(left.keys).union(right.keys).union(before.keys).union(uncertain).union(fast.keys).union(matched.keys)
            for path in observed {
                let excluded = protected.contains(path) || exclusions.excludesSavedPath(path)
                if !excluded, left[path] == right[path] {
                    fast[path] = matched[path]
                    files[path] = left[path]
                    tokens[path] = r[path]?.token
                    uncertain.remove(path)
                } else if let old = snap.stopped?.before[path],
                          old.unresolved || old.local != l[path] || old.remote != r[path] || excluded {
                    uncertain.insert(path)
                }
            }
            let newState = Baseline(job: job.id, left: a.identity, right: b.identity, files: files, revision: revision,
                                    remoteTokens: job.isDrive ? tokens : nil,
                                    uncertain: uncertain.isEmpty ? nil : uncertain.sorted(), fast: fast.isEmpty ? nil : fast)
            let state = SignedState(body: newState, checksum: try sha256(encode(newState)))
            try SyncService.checkLocation(job)
            if mode == .protect { log.protectedOnly = true }
            log.phase = "Verified"
            try persist(encode(log),journal)
            try persist(encode(state), stateURL)
            // A stale record with next == revision is harmless if cleanup fails.
            _ = unlink(pendingURL.path)
            var warning: String?
            do {
                let saveRun = retain && !steps.isEmpty
                if !temporary.isEmpty || !saveRun {
                    try stagedRun.discard(removeRun: !saveRun, journal: encode(log), finished: log.finished)
                }
                if storage == SyncService.home && mode != .off {
                    if saveRun {
                        try Retention.finish(run: run, job: job, keep: job.settings.keepRuns)
                    } else if job.settings.hasLimits {
                        try Retention.enforce(job)
                    }
                }
            } catch {
                warning = "Sync verified. Version cleanup was incomplete. Check " + store.path + ". " + error.localizedDescription
            }
            verification.finish()
            meter.finished(warning:warning)
            progress("Verified reviewed changes",1,1)
            return run
        } catch {
            if completed != IndexSet(integersIn: 0..<log.finished) {
                log.confirmedIndices = Array(completed)
            }
            log.phase = "Stopped · " + error.localizedDescription
            try? persist(encode(log),journal)
            let message = error is CancellationError ? "Stopped by request." : error.localizedDescription
            throw FylSyncError("\(message)\n\(log.finished) of \(steps.count) operations confirmed. Some changes may already be on disk. Review recovery copies and compare again.\n\(run.path)")
        }
    }
}
