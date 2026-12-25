// SPDX-License-Identifier: GPL-3.0-only
// Only post-commit runs with independent receipts can expire. This component
// never recursively deletes a directory or overwrites a pre-existing file.
import Foundation
import CryptoKit
import Darwin

enum Retention {
    private struct Journal: Decodable {
        struct Step: Decodable {
            let side: String
            let path: String
            let prior: Stamp?
            let sourceSide: String?
            let sourcePath: String?
            let source: Stamp?
        }
        let protectedOnly: Bool?
        let phase: String
        let finished: Int
        let steps: [Step]
    }
    private struct Receipt: Codable {
        let version: Int
        let job: UUID
        let name: String
        let created: UInt64
        let inventory: String
    }
    private struct Record: Codable {
        let receipt: Receipt
        let checksum: String
    }
    private static let directoryFlags = O_DIRECTORY | O_RDONLY | O_CLOEXEC
    private static let unsafe = FylSyncError("Recovery folder or journal was changed. Automatic cleanup stopped.")
    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private static func runName(_ value: String) -> Bool {
        let fields = value.utf8.split(separator: 45, omittingEmptySubsequences: false)
        guard fields.count == 3, (1...12).contains(fields[0].count), fields[1].count == 8,
              fields[2].count == 3, fields[0].allSatisfy({ (48...57).contains($0) }) else { return false }
        return fields.dropFirst().allSatisfy { part in
            part.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
        }
    }
    private static func identity(_ s: stat) -> String {
        "\(s.st_ino)/\(s.st_birthtimespec.tv_sec)/\(s.st_birthtimespec.tv_nsec)/\(s.st_mode)/\(s.st_uid)"
    }
    private static func token(_ s: stat) -> String {
        identity(s) + "/\(s.st_size)/\(s.st_mtimespec.tv_sec)/\(s.st_mtimespec.tv_nsec)/\(s.st_ctimespec.tv_sec)/\(s.st_ctimespec.tv_nsec)"
    }
    private static func pin(_ url: URL) throws -> Descriptor {
        let directory = try Descriptor(open(url.path, directoryFlags | O_NOFOLLOW_ANY), url.path)
        let info = try directory.info()
        guard info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw unsafe }
        return directory
    }
    private static func child(_ parent: Descriptor, _ name: String, directory: Bool) throws -> Descriptor {
        let flags = (directory ? directoryFlags : O_RDONLY | O_CLOEXEC | O_NONBLOCK) | O_NOFOLLOW
        let p = try parent.info()
        var entry = stat()
        guard fstatat(parent.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_dev == p.st_dev, entry.st_uid == geteuid(),
              entry.st_flags & UInt32(SF_DATALESS) == 0,
              entry.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              directory ? entry.st_mode & 0o022 == 0 : entry.st_nlink == 1 else { throw unsafe }
        let fd = try Descriptor(openat(parent.raw, name, flags), name)
        guard try token(fd.info()) == token(entry) else { throw unsafe }
        return fd
    }
    private static func read(_ dir: Descriptor, _ name: String, limit: Int) throws -> Data {
        let fd = try child(dir, name, directory: false)
        let before = try fd.info()
        guard before.st_size > 0, before.st_size <= limit else { throw unsafe }
        var data = Data(count: Int(before.st_size))
        try data.withUnsafeMutableBytes { buffer in
            var cursor = 0
            while cursor < buffer.count {
                let n = Darwin.read(fd.raw, buffer.baseAddress!.advanced(by: cursor), buffer.count - cursor)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw unsafe }
                cursor += n
            }
        }
        guard try token(fd.info()) == token(before) else { throw unsafe }
        return data
    }

    // Reconstruct the exact recovery tree from the verified operations. The
    // receipt binds path, inode, timestamps, mode and journal. Actual file
    // bytes are rehashed before expiry, including on volumes without cloning.
    private static func inventory(_ root: Descriptor, verifyBytes: Bool,
                                  cancelled: Cancelled = { false },
                                  observe: ((String, Stamp, Bool) -> Void)? = nil) throws -> String {
        let journal = try read(root, "Review.json", limit: 64 * 1024 * 1024)
        let log = try JSONDecoder().decode(Journal.self, from: journal)
        guard log.phase == "Verified", !log.steps.isEmpty, log.finished == log.steps.count else { throw unsafe }
        var files = [String: Stamp]()
        var folders = Set<String>()
        func expect(_ side: String, _ path: String, _ stamp: Stamp) throws {
            try validatePath(path, archived: true)
            guard side == "Local" || side == "Remote", stamp.size >= 0,
                  stamp.digest.utf8.count == 64, stamp.digest.utf8.allSatisfy({
                      (48...57).contains($0) || (97...102).contains($0)
                  }) else { throw unsafe }
            var prefix = side
            for part in path.split(separator: "/") {
                folders.insert(prefix)
                prefix += "/" + part
            }
            if let other = files[prefix], other != stamp { throw unsafe }
            files[prefix] = stamp
        }
        var deleted = Set<String>()
        for step in log.steps {
            if cancelled() { throw CancellationError() }
            if step.prior != nil && step.source == nil { deleted.insert(step.side + "/" + step.path) }
            if let prior = step.prior { try expect(step.side, step.path, prior) }
            if let source = step.source {
                guard let from = step.sourceSide, let path = step.sourcePath else { throw unsafe }
                if log.protectedOnly != true { try expect(from, path, source) }
            } else if step.prior == nil || step.sourceSide != nil || step.sourcePath != nil { throw unsafe }
        }
        let checkpoint = log.finished / 100 * 100
        var metadata = ["": try identity(root.info()), "#journal": sha256(journal)]
        var journalPresent = false, checkpointPresent = false
        func visit(_ folder: Descriptor, _ prefix: String) throws {
            let before = try folder.info()
            for name in try readNames(folder, prefix) {
                if cancelled() { throw CancellationError() }
                let key = prefix + name
                guard metadata[key] == nil else { throw unsafe }
                if folders.remove(key) != nil {
                    let dir = try child(folder, name, directory: true)
                    metadata[key] = try token(dir.info())
                    try visit(dir, key + "/")
                    continue
                }
                let entry = try child(folder, name, directory: false)
                let s = try entry.info()
                metadata[key] = token(s)
                if key == "Review.json" {
                    journalPresent = true
                } else if key == "LastCheckpoint.txt", checkpoint > 0 {
                    guard try read(folder, name, limit: 32) == Data(String(checkpoint).utf8) else { throw unsafe }
                    checkpointPresent = true
                } else {
                    guard let expected = files.removeValue(forKey: key), s.st_size == expected.size else { throw unsafe }
                    observe?(key, expected, deleted.contains(key))
                    if verifyBytes {
                        var hash = SHA256()
                        var buffer = [UInt8](repeating: 0, count: Int(min(max(s.st_size, 1), 1024 * 1024)))
                        var remaining = s.st_size
                        while remaining > 0 {
                            let n = Darwin.read(entry.raw, &buffer, min(buffer.count, Int(remaining)))
                            if n < 0 && errno == EINTR { continue }
                            guard n > 0 else { throw unsafe }
                            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<n])) }
                            if cancelled() { throw CancellationError() }
                            remaining -= Int64(n)
                        }
                        guard hexDigest(hash.finalize()) == expected.digest else { throw unsafe }
                    }
                }
                guard try token(entry.info()) == token(s) else { throw unsafe }
            }
            guard try token(folder.info()) == token(before) else { throw unsafe }
        }
        try visit(root, "")
        guard folders.isEmpty, files.isEmpty, journalPresent, checkpointPresent == (checkpoint > 0),
              try read(root, "Review.json", limit: 64 * 1024 * 1024) == journal else { throw unsafe }
        return try sha256(encode(metadata))
    }

    private static func record(_ name: String, in receipts: Descriptor, job: Job) throws -> Receipt {
        let data = try read(receipts, name + ".json", limit: 4096)
        let saved = try JSONDecoder().decode(Record.self, from: data)
        let receipt = saved.receipt
        guard receipt.version == 1, receipt.job == job.id, receipt.name == name,
              try sha256(encode(receipt)) == saved.checksum else { throw unsafe }
        return receipt
    }

    // The sync lock covers this call. A change in retention settings never
    // makes legacy, interrupted or unrecognised directories eligible.
    static func finish(run: URL, job: Job, keep: Int?) throws {
        guard keep.map({ (1...1000).contains($0) }) ?? true else {
            throw FylSyncError("Keep between 1 and 1,000 verified runs, or choose unlimited.")
        }
        try SyncService.checkLocation(job)
        let vault = SyncService.vault(for: job)
        let name = run.lastPathComponent
        guard run.isFileURL, runName(name), run.deletingLastPathComponent().path == vault.path else { throw unsafe }
        let store = try pin(vault)
        let live = try child(store, name, directory: true)
        let snapshot = try inventory(live, verifyBytes: false)
        let recordsURL = SyncService.home.appendingPathComponent("Retention/\(job.id.uuidString)", isDirectory: true)
        try makePrivate(recordsURL)
        let records = try pin(recordsURL)
        let receipt = Receipt(version: 1, job: job.id, name: name,
                              created: UInt64(Date().timeIntervalSince1970 * 1_000_000), inventory: snapshot)
        let box = try Record(receipt: receipt, checksum: sha256(encode(receipt)))
        let out = openat(records.raw, name + ".json", O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if out < 0 {
            guard errno == EEXIST, try record(name, in: records, job: job).inventory == snapshot else { throw unsafe }
        } else {
            let file = try Descriptor(out, name)
            try file.writeAll(encode(box))
            guard fsync(records.raw) == 0 else { throw posixFailure("Cannot flush retention receipt for", name) }
        }
        if keep != nil || job.settings.keepDays != nil || job.settings.maxVaultBytes != nil {
            var policy = job
            policy.settings.keepRuns = keep
            try enforce(policy, newest: name)
        }
    }

    // Budgets count logical file contents. APFS clones can share physical blocks.
    // Expire whole verified runs, oldest first, so a multi-file recovery stays coherent.
    static func enforce(_ job: Job, newest: String? = nil, now: Date = Date(),
                        clearing: Set<String>? = nil, cancelled: Cancelled = { false }) throws {
        try SyncService.checkLocation(job)
        guard clearing != nil || job.settings.hasLimits else { return }
        let url = SyncService.vault(for: job)
        let recordsURL = SyncService.home.appendingPathComponent("Retention/\(job.id.uuidString)", isDirectory: true)
        var info = stat()
        if lstat(recordsURL.path, &info) != 0 && errno == ENOENT && clearing == nil { return }
        let store = try pin(url)
        let records = try pin(recordsURL)
        var candidates = [(receipt: Receipt, bytes: Int64)]()
        for name in try readNames(store, url.path) where runName(name) {
            if cancelled() { throw CancellationError() }
            if let clearing, !clearing.contains(name) { continue }
            var bytes: Int64 = 0
            guard let saved = try? record(name, in: records, job: job),
                  let past = try? child(store, name, directory: true),
                  (try? inventory(past, verifyBytes: false, cancelled: cancelled, observe: { _, stamp, _ in
                      bytes += stamp.size
                  })) == saved.inventory else { continue }
            candidates.append((saved,bytes))
        }
        if cancelled() { throw CancellationError() }
        if let clearing, Set(candidates.map { $0.receipt.name }) != clearing {
            throw FylSyncError("The vault changed. Refresh it before clearing.")
        }
        candidates.sort {
            if $0.receipt.name == $1.receipt.name { return false }
            if $0.receipt.name == newest { return true }
            if $1.receipt.name == newest { return false }
            return ($0.receipt.created, $0.receipt.name) > ($1.receipt.created, $1.receipt.name)
        }
        let cutoff = job.settings.keepDays.map { now.timeIntervalSince1970 - Double($0) * 86400 }
        var remaining = job.settings.maxVaultBytes ?? Int64.max
        var expired = false
        var skipped = false
        for (index, candidate) in candidates.enumerated() {
            let older = candidate.receipt
            if let cutoff, Double(older.created) / 1_000_000 < cutoff { expired = true }
            if clearing != nil || index >= (job.settings.keepRuns ?? Int.max) || candidate.bytes > remaining { expired = true }
            if !expired { remaining -= candidate.bytes; continue }
            if cancelled() { throw CancellationError() }
            guard let past = try? child(store, older.name, directory: true),
                  (try? inventory(past, verifyBytes: true, cancelled: cancelled)) == older.inventory else {
                if cancelled() { throw CancellationError() }
                skipped = true
                continue
            }
            try SyncService.checkLocation(job)
            // Isolation must be on the same volume as the files, even when
            // the receipts live on the Mac and the vault is on another disk.
            let external = job.settings.vaultLocation != nil
            try expire(older, from: store, through: external ? store : records,
                       recordsURL: external ? url : recordsURL)
            if (try? record(older.name, in: records, job: job))?.inventory == older.inventory {
                _ = unlinkat(records.raw, older.name + ".json", 0)
            }
        }
        if skipped { throw unsafe }
    }

    // Atomically isolate the candidate first. A final inventory of the moved
    // inode rejects a swapped folder or a late edit. Never fall back to unlink.
    private static func expire(_ receipt: Receipt, from vault: Descriptor, through records: Descriptor,
                               recordsURL: URL) throws {
        let name = receipt.name
        let isolated = "FylSync-" + receipt.job.uuidString + "-" + name + "-" + UUID().uuidString
        guard renameatx_np(vault.raw, name, records.raw, isolated, UInt32(RENAME_EXCL)) == 0 else {
            throw posixFailure("Cannot isolate verified recovery folder", name)
        }
        do {
            let candidate = try child(records, isolated, directory: true)
            guard try inventory(candidate, verifyBytes: false) == receipt.inventory,
                  try identity(pin(recordsURL).info()) == identity(records.info()) else { throw unsafe }
            #if FYLSYNC_TESTS
            // Tests never send anything to the user's Trash.
            let testTrash = (try vault.info().st_dev == pin(SyncService.home).info().st_dev ? SyncService.home : recordsURL.deletingLastPathComponent()).appendingPathComponent("SimulatedTrash", isDirectory: true)
            try makePrivate(testTrash)
            let target = try pin(testTrash)
            guard renameatx_np(records.raw, isolated, target.raw, isolated, UInt32(RENAME_EXCL)) == 0 else {
                throw posixFailure("Cannot simulate Trash", name)
            }
            #else
            try FileManager.default.trashItem(at: recordsURL.appendingPathComponent(isolated), resultingItemURL: nil)
            #endif
        } catch {
            guard renameatx_np(records.raw, isolated, vault.raw, name, UInt32(RENAME_EXCL)) == 0 else {
                throw FylSyncError("Could not restore the isolated recovery folder. Inspect \(recordsURL.path)/\(isolated).")
            }
            throw error
        }
        guard fsync(vault.raw) == 0, fsync(records.raw) == 0 else { throw posixFailure("Cannot flush retention changes", name) }
    }
}

extension Retention {
    // Only committed, inventoried runs qualify. This uses the same metadata
    // check as retention. No media files are read into memory while browsing.
    private static func versions(_ job: Job, run: String, root: Descriptor, records: Descriptor,
                                 cancelled: Cancelled) throws -> [VaultVersion] {
        guard runName(run) else { throw unsafe }
        let saved = try record(run, in: records, job: job)
        let folder = try child(root, run, directory: true)
        var entries = [VaultVersion]()
        let digest = try inventory(folder, verifyBytes: false, cancelled: cancelled) { key, stamp, deleted in
            let parts = key.split(separator: "/", maxSplits: 1)
            entries.append(VaultVersion(jobID: job.id, run: run, created: saved.created,
                path: String(parts[1]), remote: parts[0] == "Remote", stamp: stamp, deleted: deleted))
        }
        guard digest == saved.inventory else { throw unsafe }
        return entries
    }

    static func catalog(_ job: Job, progress: Report, cancelled: Cancelled) throws -> VaultCatalog {
        try SyncService.checkLocation(job)
        let url = SyncService.vault(for: job)
        var st = stat()
        if lstat(url.path, &st) != 0 && errno == ENOENT { return VaultCatalog() }
        let root = try pin(url)
        let names = try readNames(root, url.path).filter(runName).sorted(by: >)
        let recordURL = SyncService.home.appendingPathComponent("Retention/\(job.id.uuidString)")
        var result = VaultCatalog()
        func measure(_ folder: Descriptor, depth: Int = 0) throws {
            guard depth <= 132 else { result.incomplete = true; return }
            for name in try readNames(folder, "Version Vault") {
                if cancelled() { throw CancellationError() }
                var entry = stat()
                guard fstatat(folder.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                      try entry.st_dev == folder.info().st_dev else { result.incomplete = true; continue }
                if entry.st_mode & S_IFMT == S_IFDIR {
                    if let directory = try? child(folder, name, directory: true) { try measure(directory, depth: depth + 1) }
                    else { result.incomplete = true }
                } else if entry.st_mode & S_IFMT == S_IFREG {
                    result.allocated += Int64(entry.st_blocks) * 512
                }
            }
        }
        try measure(root)
        if lstat(recordURL.path, &st) != 0 && errno == ENOENT { result.unavailable = names.count; return result }
        let records = try pin(recordURL)
        for (index, name) in names.enumerated() {
            if cancelled() { throw CancellationError() }
            progress("Checking recovery folders", index, names.count)
            // Saving an identical comparison also writes an empty journal.
            // Uncommitted and pre-receipt runs remain accessible in Finder.
            if fstatat(records.raw, name + ".json", &st, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT { result.unavailable += 1; continue }
            do {
                result.items += try versions(job, run: name, root: root, records: records, cancelled: cancelled)
            } catch is CancellationError { throw CancellationError() }
            catch { result.unavailable += 1 }
        }
        result.items.sort {
            if $0.created != $1.created { return $0.created > $1.created }
            if $0.path != $1.path { return $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            return !$0.remote && $1.remote
        }
        return result
    }

    static func verifiedSource(_ item: VaultVersion, job: Job, cancelled: Cancelled) throws -> URL {
        try SyncService.checkLocation(job)
        guard job.id == item.jobID, runName(item.run) else { throw FylSyncError("Wrong recovery folder for this pair.") }
        let url = SyncService.vault(for: job)
        do {
            let records = try pin(SyncService.home.appendingPathComponent("Retention/\(job.id.uuidString)"))
            guard try versions(job, run: item.run, root: pin(url), records: records,
                               cancelled: cancelled).contains(item) else { throw unsafe }
        } catch is CancellationError { throw CancellationError() }
        catch { throw FylSyncError("This recovery copy changed or is unavailable. Reopen the vault and check the original run in Finder.") }
        return url.appendingPathComponent(item.run).appendingPathComponent(item.key)
    }
}
