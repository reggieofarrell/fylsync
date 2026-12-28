// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Use Scripts/test-scale.sh")
#endif
import Foundation
import CryptoKit
import Darwin

// Inert synthetic binary fixtures only. All offsets, byte counts and hashes
// are checked independently of the manifests returned by SyncService.
@main enum Scale {
    static let mib = 1024 * 1024
    static let fm = FileManager.default
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw FylSyncError("Scale test failed: " + message) }
    }
    static func generate(_ url: URL, size: Int, seed: Int) throws -> String {
        if size <= 4 * mib + 64 {
            var data = Data(repeating: UInt8(seed % 251), count: size)
            data.replaceSubrange(0..<8, with: String(format: "%08d", seed).utf8)
            try data.write(to: url, options: .withoutOverwriting)
            return sha256(data)
        }
        let descriptor = try Descriptor(open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600), url.path)
        var digest = SHA256()
        var offset = 0
        while offset < size {
            let length = min(mib, size - offset)
            let index = offset / mib
            try autoreleasepool {
                var bytes = Data(repeating: UInt8(truncatingIfNeeded: index * 173 + seed), count: length)
                // Every block has a unique 64-bit position marker at both ends,
                // including the short tail above the 32-bit boundary.
                var marker = UInt64(offset).littleEndian
                withUnsafeBytes(of: &marker) {
                    bytes.replaceSubrange(0..<8, with: $0)
                    bytes.replaceSubrange((length - 8)..<length, with: $0)
                }
                digest.update(data: bytes)
                try bytes.withUnsafeBytes { buffer in
                    var written = 0
                    while written < length {
                        let n = Darwin.write(descriptor.raw, buffer.baseAddress!.advanced(by: written), length - written)
                        if n < 0 && errno == EINTR { continue }
                        guard n > 0 else { throw posixFailure("Cannot generate fixture", url.path) }
                        written += n
                    }
                }
            }
            offset += length
        }
        try require(fsync(descriptor.raw) == 0, "fixture fsync")
        try require(try descriptor.info().st_size == size, "fixture size")
        return hexDigest(digest.finalize())
    }
    static func compareBytes(_ a: URL, _ b: URL) throws {
        let first = try Descriptor(open(a.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY), a.path)
        let second = try Descriptor(open(b.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY), b.path)
        try require(fylsync_compare_fds(first.raw, second.raw) == 1, "recovery bytes for \(a.lastPathComponent)")
    }
    static func report(_ text: String) { print(text); fflush(stdout) }

    static func run() throws {
        let root = SyncService.home.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("FylSync-scale-"))
        let start = Date()
        try testStreamIntegrity(root: root)
        let local = root.appendingPathComponent("local"), remote = root.appendingPathComponent("remote")
        for folder in [local, remote] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        let off = ProcessInfo.processInfo.environment["FYLSYNC_SCALE_OFF"] == "1"
        let job = Job(name: "Scale", local: local.path, remote: remote.path, isDrive: false, settings: SyncSettings(vaultMode: off ? .off : .full))
        let n = 2200
        let big = CommandLine.arguments.contains("--large")
        let bigFile = big || CommandLine.arguments.contains("--large-file")
        let largest = bigFile ? 4096 * mib + 65573 : 32 * mib
        var count: Int64 = 0
        var expected = [String: String]()
        report("Generating \(n) files. Largest file \(largest) bytes.")
        for i in 0..<n {
            let bucket = "Session \(i / 100)/Samples"
            if i % 100 == 0 {
                try fm.createDirectory(at: local.appendingPathComponent(bucket), withIntermediateDirectories: true)
            }
            let size = i == 0 ? largest : (big ? 4 * mib : 1024) + (i % 57)
            let path = "\(bucket)/fixture-\(i).bin"
            expected[path] = try autoreleasepool {
                try generate(local.appendingPathComponent(path), size: size, seed: i)
            }
            count += Int64(size)
        }
        let compare = { try SyncService.compare(job, progress: { _,_,_ in }, cancelled: { false }) }
        let started = Date()
        let scan = try SyncService.compatibility(job, progress: { _,_,_ in }, cancelled: { false })
        try require(scan.metadataOnly && scan.issues.isEmpty && scan.leftCount == n && scan.rightCount == 0,
                    "preflight counts before first sync")
        report("PASS – read-only scan of \(n) files in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        let coldStart = Date()
        var cold: [ScanStats] = []
        let plan = try SyncService.compare(job, progress:{_,_,_ in}, cancelled:{false},
            scanning:{ if let sample = $0 { cold.append(sample) } })
        let elapsed = Date().timeIntervalSince(coldStart)
        try require(cold.last?.read == count && cold.last?.toRead == count && cold.last?.files == n, "cold bytes")
        try require(cold.last?.stage == .complete && cold.last?.fraction == 1 &&
                    cold.dropLast().allSatisfy { ($0.fraction ?? 0) < 1 } &&
                    cold.contains { $0.stage == .comparing && $0.compared == n }, "comparison stage totals")
        if bigFile {
            try require(cold.contains { $0.read > 0 && $0.read < $0.toRead && $0.rate > 0 &&
                ($0.remaining ?? 0) > 0 && !$0.file.isEmpty }, "active progress and estimated time")
        }
        let warmStart = Date()
        var warm: ScanStats?
        let repeatPlan = try SyncService.compare(job, progress:{_,_,_ in}, cancelled:{false},
            scanning:{ if let sample = $0 { warm = sample } })
        try require(warm?.read == 0 && warm?.cached == n && repeatPlan.changes == plan.changes, "warm cache")
        report("PASS – cold \(String(format: "%.2f", elapsed)) s, cached \(String(format: "%.2f", Date().timeIntervalSince(warmStart))) s, \(n) hits, zero payload bytes reread")
        try require(plan.changes.count == n && plan.changes.allSatisfy { $0.action == .upload }, "first comparison")
        try require(plan.local.mapValues(\.digest) == expected, "generated hashes vs source scan")
        var seen = Set<String>()
        let vault = try SyncService.apply(plan, resolutions: [:], progress: { s,i,total in
            if total > 0 && i % 500 == 0 {
                let label = "\(s.split(separator: "·").first!)\(i)/\(total)"
                if seen.insert(label).inserted { report(label) }
            }
        }, cancelled: { false })
        let after = try compare()
        try require(!after.initial && after.changes.isEmpty, "agreement after transfer")
        try require(after.remote.mapValues(\.digest) == expected && after.local.mapValues(\.digest) == expected, "round-trip hashes")
        try require(fm.fileExists(atPath: vault.path) == !off, "expected vault mode")
        if off {
            let catalog = try SyncService.vaultContents(job, progress: { _,_,_ in }, cancelled: { false })
            try require(catalog.items.isEmpty && catalog.unavailable == 0 && catalog.allocated == 0, "no staged copies left")
        }
        for (path, item) in after.remote {
            try autoreleasepool {
                let saved = (off ? local : vault.appendingPathComponent("Local")).appendingPathComponent(path)
                try compareBytes(remote.appendingPathComponent(path), saved)
                try require(item.size == plan.local[path]?.size, "destination size")
            }
        }
        let delta = "Session 0/Samples/fixture-1.bin"
        try Data("new".utf8).write(to: remote.appendingPathComponent(delta))
        let update = try compare()
        try require(update.changes.count == 1 && update.changes.first?.action == .download &&
                    update.changes.first?.path == delta, "one edit isolated")
        var usage = rusage()
        try require(getrusage(RUSAGE_SELF, &usage) == 0, "memory measurement")
        let peakMiB = Double(usage.ru_maxrss) / Double(mib) // macOS reports bytes
        try require(peakMiB < 256, "peak RSS \(peakMiB) MiB")
        report("PASS – \(n) files, \(count) bytes, largest \(largest). Destination bytes matched. Vault \(job.settings.historyMode.title). One edit isolated. Peak RSS \(String(format: "%.1f", peakMiB)) MiB. Elapsed \(Int(Date().timeIntervalSince(start))) s.")
        // Restore the one deliberately edited file to match its original.
        try fm.removeItem(at:remote.appendingPathComponent(delta))
        try fm.copyItem(at:local.appendingPathComponent(delta),to:remote.appendingPathComponent(delta))
        try existingCopies(local,remote,paths:Array(expected.keys),bytes:count)
    }
    // Model a pre-existing backup from another app with preserved timestamps.
    static func existingCopies(_ local: URL, _ remote: URL, paths: [String], bytes: Int64) throws {
        let time = Date(timeIntervalSince1970: 1750000000)
        for path in paths {
            for side in [local, remote] {
                try fm.setAttributes([.modificationDate:time], ofItemAtPath:side.appendingPathComponent(path).path)
            }
        }
        let pair = Job(name:"Existing copies", local:local.path, remote:remote.path, isDrive:false,
                       settings:SyncSettings(comparison:.fast))
        var last: ScanStats?
        let start = Date()
        let fast = try SyncService.compare(pair, progress:{_,_,_ in}, cancelled:{false}, scanning:{
            if let value = $0 { last = value }
        })
        try require(fast.fastMatches.count == paths.count && fast.changes.isEmpty && last?.read == 0 &&
                    last?.bytes == 2 * bytes && last?.files == 2 * paths.count, "fast mirrored set")
        var repeatStats = [ScanStats]()
        _ = try SyncService.compare(pair, progress:{_,_,_ in}, cancelled:{false}, scanning:{
            if let value = $0 { repeatStats.append(value) }
        })
        try require(repeatStats.first?.expectedFiles == 2 * paths.count &&
                    repeatStats.contains { $0.stage == .listing && $0.files == paths.count && ($0.fraction ?? 0) > 0 } &&
                    repeatStats.last?.fraction == 1 && repeatStats.last?.read == 0, "Fast progress without hashing")
        report("PASS – Fast matched \(paths.count) existing pairs, \(2 * bytes) bytes across both folders, zero content bytes read in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
    }
    static func main() {
        do { try run() }
        catch { print(error.localizedDescription); exit(1) }
    }
}
