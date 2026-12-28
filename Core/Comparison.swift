// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

private func readCache(_ path: String, limit: Int64) -> Data? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
          s.st_uid == geteuid(), s.st_size > 64, s.st_size < limit,
          let data = try? handle.readToEnd(), data.count == s.st_size else { return nil }
    let payload = data.dropFirst(64)
    return data.prefix(64).elementsEqual(sha256(payload).utf8) ? payload : nil
}

// Cache loss only costs another read. The sync history is always independent.
struct ChecksumCache: Codable, Equatable {
    let job: UUID
    let leftID: String
    let rightID: String
    var left = [String:Stamp]()
    var right = [String:Stamp]()

    static func url(_ job: UUID, in storage: URL) -> URL {
        storage.appendingPathComponent(job.uuidString + ".checksums")
    }

    static func load(_ job: UUID, left: String, right: String, in storage: URL) -> Self? {
        let path = url(job, in: storage).path
        guard let payload = readCache(path, limit: 512 * 1024 * 1024),
              let cache = try? JSONDecoder().decode(Self.self, from: payload),
              cache.job == job, cache.leftID == left, cache.rightID == right else { return nil }
        return cache
    }

    func save(in storage: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? persist(Data(sha256(data).utf8) + data, Self.url(job, in: storage))
    }
}

// Counts are only a display hint. Keep them separate so a Full comparison
// never needs to load the checksum cache and Fast can remember unhashed files.
struct ScanCounts: Codable, Equatable {
    var left = 0
    var right = 0
}

struct ScanHistory {
    let url: URL
    private let scope: String
    private struct Entry: Codable {
        let scope: String
        let counts: ScanCounts
    }
    static func url(_ job: UUID, in storage: URL) -> URL {
        storage.appendingPathComponent(job.uuidString + ".scan-counts")
    }
    init(_ job: Job, left: String, right: String, in storage: URL) throws {
        url = Self.url(job.id, in: storage)
        let fields = [[job.id.uuidString, left, right], job.settings.inclusions ?? [], job.settings.exclusions]
        scope = sha256(try JSONEncoder().encode(fields))
    }
    func load() -> ScanCounts? {
        guard let data = readCache(url.path, limit: 1024),
              let entry = try? JSONDecoder().decode(Entry.self, from: data), entry.scope == scope,
              (0...Int.max/4).contains(entry.counts.left), (0...Int.max/4).contains(entry.counts.right)
        else { return nil }
        return entry.counts
    }
    func save(_ counts: ScanCounts) {
        guard let data = try? JSONEncoder().encode(Entry(scope: scope, counts: counts)) else { return }
        try? persist(Data(sha256(data).utf8) + data, url)
    }
}

struct ScanStats {
    enum Stage { case preparing, listing, hashing, checking, comparing, finishing, complete }
    var side = ScanIssue.Side.left
    var file = ""
    var files = 0
    var bytes: Int64 = 0
    var cached = 0
    var matched = 0
    var checked = 0
    var toCheck = 0
    var read: Int64 = 0
    var toRead: Int64 = 0
    var rate = 0.0
    var filesPerSecond = 0.0
    var remaining: Double?
    var verifying = false
    var stage = Stage.preparing
    var fraction: Double?
    var expectedFiles: Int?
    var listingRemaining: Double?
    var compared = 0
    var paths = 0
    var hashing: Bool { checked < toCheck }
}

typealias ScanCallback = (ScanStats?) -> Void

// Disk hashing may overlap Drive enumeration. Serialize reports and throttle at
// the source so a cache hit or a 1 MiB block need not enqueue a UI update.
final class ScanMeter {
    private let lock = NSLock()
    private var value = ScanStats()
    private let report: ScanCallback
    private let clock: () -> TimeInterval
    private let started: TimeInterval
    private var hashStart: TimeInterval?
    private var last = -Double.infinity
    private let history: ScanHistory?
    private let previous: ScanCounts?
    private var baselineCount = 0
    private var counts = ScanCounts()
    private var leftDone = false
    private var rightDone = false
    private var listingShare = 0.0

    init(verifying: Bool, history: ScanHistory?, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         report: @escaping ScanCallback) {
        value.verifying = verifying
        self.report = report
        self.history = history
        previous = history?.load()
        self.clock = clock
        started = clock()
    }

    // These are estimates of overall work, never a prediction of total duration.
    // Leave more room for reading contents on a cold or Full comparison.
    func start(expectHashing: Bool, baselineCount: Int = 0) {
        self.baselineCount = baselineCount
        listingShare = expectHashing ? 0.15 : 0.75
        value.stage = .listing
        emit(force: true)
    }

    private func estimate(_ count: Int, done: Bool, prior: Int?, other: Int) -> Int {
        if done { return count }
        let target = prior ?? other
        if count <= target { return target }
        // Add headroom as the folder outgrows its previous file count.
        return count + max(1, count / 10)
    }

    private func advance(_ fraction: Double) {
        value.fraction = max(value.fraction ?? 0, min(0.99, fraction))
    }

    private func emit(force: Bool = false) {
        let now = clock()
        guard force || now - last >= 0.12 else { return }
        last = now
        if value.stage == .listing {
            value.filesPerSecond = Double(value.files) / max(0.001, now - started)
            if let previous, previous.left + previous.right > 0 {
                updateListing(previous, elapsed: now - started)
            } else if previous == nil && baselineCount > 0 {
                updateListing(ScanCounts(left: baselineCount, right: baselineCount), elapsed: now - started)
            } else if (leftDone && counts.left > 0) || (rightDone && counts.right > 0) {
                updateListing(nil, elapsed: now - started)
            }
        } else if value.stage == .hashing {
            let ratio = value.toRead > 0 ? Double(value.read) / Double(value.toRead)
                : Double(value.checked) / Double(max(1, value.toCheck))
            advance(listingShare + (0.90 - listingShare) * ratio)
        }
        if let hashStart, now > hashStart {
            value.rate = Double(value.read) / (now - hashStart)
            value.remaining = value.rate > 0 ? Double(max(0, value.toRead - value.read)) / value.rate : nil
        }
        report(value)
    }
    private func updateListing(_ prior: ScanCounts?, elapsed: Double) {
        let total = estimate(counts.left, done: leftDone, prior: prior?.left, other: counts.right)
            + estimate(counts.right, done: rightDone, prior: prior?.right, other: counts.left)
        value.expectedFiles = total
        advance(listingShare * Double(value.files) / Double(max(1, total)))
        value.listingRemaining = nil
        if elapsed >= 1, value.filesPerSecond > 0, total > value.files {
            value.listingRemaining = Double(total - value.files) / value.filesPerSecond
        }
    }

    func listed(_ side: ScanIssue.Side) {
        lock.withLock {
            if side == .left { leftDone = true } else { rightDone = true }
            if leftDone && rightDone {
                value.expectedFiles = nil
                value.listingRemaining = nil
                value.stage = value.hashing ? .hashing : .checking
                advance(listingShare)
            }
            emit(force: true)
        }
    }

    func found(_ path: String, side: ScanIssue.Side, size: Int64, cached: Bool = false) {
        lock.withLock {
            if !value.hashing { value.file = path; value.side = side }
            if side == .left { counts.left += 1 } else { counts.right += 1 }
            value.files += 1
            value.bytes = min(Int64.max - value.bytes, size) + value.bytes
            if cached { value.cached += 1 }
            emit()
        }
    }
    func prepare(files: Int, bytes: Int64, cached: Int, matched: Int) {
        lock.withLock {
            value.toCheck += files
            value.toRead += min(Int64.max - value.toRead, bytes)
            value.cached += cached
            value.matched += matched
        }
    }
    func begin(_ path: String, side: ScanIssue.Side) {
        lock.withLock {
            value.side = side
            value.file = path
            let first = hashStart == nil
            if first { hashStart = clock() }
            if leftDone && rightDone { value.stage = .hashing }
            emit(force: first)
        }
    }
    func add(_ count: Int) {
        lock.withLock {
            value.read += min(Int64.max - value.read, Int64(count))
            emit()
        }
    }
    func checked() { lock.withLock { value.checked += 1; emit() } }

    // Both workers have joined. All subsequent reports come from the planner.
    func checking() {
        value.stage = .checking
        advance(0.90)
        emit(force: true)
    }
    func comparing(_ completed: Int, of total: Int) {
        let first = value.stage != .comparing
        value.stage = .comparing
        value.compared = completed
        value.paths = total
        advance(0.92 + 0.06 * Double(completed) / Double(max(1, total)))
        emit(force: first || completed == total)
    }
    func finishing() {
        value.stage = .finishing
        advance(0.99)
        emit(force: true)
    }
    func finish() {
        if counts != previous { history?.save(counts) }
        value.stage = .complete
        value.fraction = 1
        emit(force: true)
    }
}

extension ScanInventory {
    // Reuse only real SHA-256 values from this side of this pair. The token
    // includes device, inode, birth time, size, modification and change times.
    func prepare(matched: [String:FastMatch]) -> [String:Stamp] {
        var result = inspected
        var bytes: Int64 = 0
        var needed = 0
        for (path, entry) in entries where matched[path] == nil {
            if let value = cached[path], entry.cacheable, value.token == entry.token, value.size == entry.size {
                result[path] = value
            } else {
                needed += 1
                bytes += min(Int64.max - bytes, entry.size)
            }
        }
        meter?.prepare(files: needed, bytes: bytes, cached: result.count - inspected.count, matched: matched.count)
        return result
    }

    func hashFiles(_ disk: Disk, into files: inout [String:Stamp], matched: [String:FastMatch],
                   stopped: () -> Bool) throws {
        guard let meter else { return }
        var buffer = [UInt8]()
        // Preserve directory order on rotating disks.
        for path in order where files[path] == nil && matched[path] == nil {
            if stopped() { throw CancellationError() }
            guard let entry = entries[path] else { continue }
            meter.begin(path, side: side)
            do {
                files[path] = try disk.checksum(path, entry: entry, buffer: &buffer, stopped: stopped, read: meter.add)
            } catch let error as FylSyncError where error.itemOnly {
                skip(path, error.message)
            }
            meter.checked()
        }
    }
}
