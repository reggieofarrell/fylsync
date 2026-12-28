// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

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
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
              s.st_uid == geteuid(), s.st_size > 64, s.st_size < 512 * 1024 * 1024,
              let data = try? handle.readToEnd(), data.count == s.st_size else { return nil }
        let payload = data.dropFirst(64)
        guard data.prefix(64).elementsEqual(sha256(payload).utf8),
              let cache = try? JSONDecoder().decode(Self.self, from: payload),
              cache.job == job, cache.leftID == left, cache.rightID == right else { return nil }
        return cache
    }

    func save(in storage: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? persist(Data(sha256(data).utf8) + data, Self.url(job, in: storage))
    }
}

struct ScanStats {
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
    var hashing: Bool { checked < toCheck }
}

typealias ScanCallback = (ScanStats?) -> Void

// Disk hashing may overlap Drive enumeration. Serialize reports and throttle at
// the source so a cache hit or a 1 MiB block need not enqueue a UI update.
final class ScanMeter {
    private let lock = NSLock()
    private var value = ScanStats()
    private let report: ScanCallback
    private let started = ProcessInfo.processInfo.systemUptime
    private var hashStart: TimeInterval?
    private var last = -Double.infinity

    init(verifying: Bool, report: @escaping ScanCallback) {
        value.verifying = verifying
        self.report = report
    }
    private func emit(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - last >= 0.12 else { return }
        last = now
        value.filesPerSecond = Double(value.files) / max(0.001, now - started)
        if let hashStart, now > hashStart {
            value.rate = Double(value.read) / (now - hashStart)
            value.remaining = value.rate > 0 ? Double(max(0, value.toRead - value.read)) / value.rate : nil
        }
        report(value)
    }
    func found(_ path: String, side: ScanIssue.Side, size: Int64, cached: Bool = false) {
        lock.withLock {
            if !value.hashing { value.file = path; value.side = side }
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
            if first { hashStart = ProcessInfo.processInfo.systemUptime }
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
    func finish() { lock.withLock { emit(force: true) } }
}

extension ScanInventory {
    // Reuse only real SHA-256 values from this side of this pair. The token
    // includes device, inode, birth time, size, modification and change times.
    func prepare(matched: [String:FastMatch]) -> [String:Stamp] {
        var result = [String:Stamp]()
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
        meter?.prepare(files: needed, bytes: bytes, cached: result.count, matched: matched.count)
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
