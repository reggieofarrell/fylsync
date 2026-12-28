// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Disposable storage only")
#endif
import Foundation

@main struct ComparisonTests {
    static func main() {
        do { try run() } catch { print("FAIL – \(error.localizedDescription)"); exit(1) }
    }

    static func run() throws {
        let fm = FileManager.default, home = SyncService.home
        let tmp = home.deletingLastPathComponent()
        precondition(tmp.lastPathComponent.hasPrefix("FylSync-comparison-"))
        let a = tmp.appendingPathComponent("Source"), b = tmp.appendingPathComponent("Backup")
        for dir in [a,b] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
        var pair = Job(name: "Test", local: a.path, remote: b.path, isDrive: false)
        let silent: Report = { _,_,_ in }
        var samples: [ScanStats] = []
        let observe: ScanCallback = { if let s = $0 { samples.append(s) } }
        func preview() throws -> Plan {
            samples = []
            return try SyncService.compare(pair, progress: silent, cancelled: { false }, scanning: observe)
        }
        func sync(_ plan: Plan) throws {
            samples = []
            _ = try SyncService.apply(plan, resolutions: [:], progress: silent, cancelled: { false }, scanning: observe)
        }
        func check(_ condition: @autoclosure () throws -> Bool, _ why: String) throws {
            guard try condition() else { throw FylSyncError(why) }
        }
        func reject(_ why: String, _ block: () throws -> Void) throws {
            do { try block() } catch { return }
            throw FylSyncError("Expected refusal: " + why)
        }
        func write(_ root: URL, _ name: String, _ text: String, seconds: Double = 0) throws {
            let url = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: url, options: .atomic)
            try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970: 1720000000 + seconds)], ofItemAtPath: url.path)
        }
        let legacy = try JSONDecoder().decode(SyncSettings.self, from: JSONEncoder().encode(pair.settings))
        try check(legacy.comparisonMode == .cached, "upgrade default")
        for mode in ComparisonMode.allCases {
            pair.settings.comparison = mode
            try check(try JSONDecoder().decode(Job.self, from: JSONEncoder().encode(pair)) == pair, "mode persistence")
        }
        pair.settings.comparison = .fast
        for side in [a,b] {
            try write(side, "song", "abcd")
            try write(side, "future-delete", "another")
            try write(side, "same", "unchanged")
        }
        let first = try preview()
        try check(first.fastMatches.count == 3 && first.leftCount == 3 && first.rightCount == 3 &&
                  first.changes.isEmpty && first.initial && samples.last?.read == 0 && samples.last?.files == 6, "metadata-only match")
        try sync(first)
        try check(samples.allSatisfy { $0.read == 0 } && samples.last?.verifying == true, "save fast comparison without reread")
        try check(try !preview().initial, "fast baseline persists")
        try write(a,"song","bcda")
        try fm.removeItem(at: b.appendingPathComponent("future-delete"))
        let edits = try preview()
        try check(edits.changes.count == 2 && edits.changes.first { $0.path == "song" }?.action == .upload &&
                  edits.changes.first { $0.path == "future-delete" }?.action == .deleteLocal, "metadata history edit and deletion")
        try check(samples.last?.read == 15, "hash only changed paths and counterparts")
        try sync(edits)
        try check(samples.last?.read == 8 && samples.last?.matched == 2, "verify affected contents and preserve unrelated fast match")
        try check(try preview().changes.isEmpty, "agreement after fast sync")
        try write(b,"song","ABCD")
        let stale = try preview()
        try write(a,"same","different")
        try reject("changed fast match") { try sync(stale) }
        try check(try String(contentsOf:a.appendingPathComponent("song"),encoding:.utf8) == "bcda","stale preview wrote nothing")
        try sync(preview())
        print("PASS – mode persistence, metadata matches, same-size edits, deletions, stale matches, final verification")

        try write(a,"collision","1111")
        try write(b,"collision","2222")
        let fast = try preview()
        try check(fast.fastMatches["collision"] != nil && fast.changes.isEmpty, "explicit Fast tradeoff")
        try sync(fast)
        pair.settings.comparison = .full
        let full = try preview()
        try check(full.fastMatches.isEmpty && full.changes.first?.action == .conflict &&
                  samples.last?.read == 34 && samples.last?.cached == 0, "Full detects hidden differences")
        pair.settings.comparison = .fast
        try check(try preview().changes == full.changes && samples.last?.read == 0, "fast never hides cached disagreement")
        pair.settings.comparison = .cached
        let cached = try preview()
        try check(cached.changes == full.changes && samples.last?.cached == 6 && samples.last?.read == 0, "persistent hits")
        let url = ChecksumCache.url(pair.id, in: home)
        try Data("not a checksum".utf8).write(to:url)
        try check(try preview().changes == full.changes && samples.last?.read == 34, "cache damage falls back to reading")
        let intact = try Data(contentsOf:url)
        _ = try SyncService.compatibility(pair, progress:silent, cancelled:{false})
        try check(try Data(contentsOf:url) == intact, "compatibility leaves cache alone")
        let song = a.appendingPathComponent("song")
        let originalDate = try fm.attributesOfItem(atPath:song.path)[.modificationDate]!
        let file = try FileHandle(forWritingTo:song)
        try file.write(contentsOf:Data("1234".utf8))
        try file.close()
        try fm.setAttributes([.modificationDate:originalDate], ofItemAtPath:song.path)
        let changed = try preview()
        try check(changed.changes.contains { $0.path == "song" && $0.action == .upload } && samples.last?.read == 4,
                  "ctime invalidates an in-place edit with restored mtime")
        try write(a,"song","5678")
        try reject("cache revalidation") { try sync(changed) }
        let savedID = pair.id
        pair.id = UUID()
        try intact.write(to:ChecksumCache.url(pair.id, in:home))
        _ = try preview()
        try check(samples.last?.read == 34, "cache isolated by pair")
        pair.id = savedID
        print("PASS – equal-metadata collision, full refresh, cold and warm cache, damaged cache, pair isolation, timestamp restoration")

        let big = b.appendingPathComponent("large.bin")
        try Data(repeating:7,count:8 * 1024 * 1024 + 9).write(to:big)
        let before = try Data(contentsOf:url)
        var stop = false
        try reject("cancellation during hashing") {
            _ = try SyncService.compare(pair, progress:silent, cancelled:{stop}, scanning:{ stats in
                if let stats, stats.hashing { stop = true }
            })
        }
        try check(stop && (try Data(contentsOf:url)) == before, "cancel did not publish partial cache")
        let bigPlan = try preview()
        try check(bigPlan.changes.contains { $0.path == "large.bin" } && samples.last?.read == 8 * 1024 * 1024 + 9 &&
                  samples.last?.toRead == samples.last?.read && samples.last?.rate ?? 0 > 0, "large-file accounting")
        try check(samples.contains { $0.hashing && !$0.file.isEmpty }, "active file")
        try check(try preview().changes == bigPlan.changes && samples.last?.read == 0, "large cache")
        print("PASS – cancellation, partial block, progress, filename and byte totals")
        // Exercise Fast with protected subtrees, deferred rows and filters.
        let c = tmp.appendingPathComponent("Third"), d = tmp.appendingPathComponent("Fourth")
        for side in [c,d] {
            try fm.createDirectory(at:side,withIntermediateDirectories:false)
            try write(side,"first","identical")
            try write(side,"time","equal",seconds:side == c ? 1 : 10)
            try write(side,"ignored","old")
        }
        pair = Job(name:"New",local:c.path,remote:d.path,isDrive:false,settings:SyncSettings(comparison:.fast))
        try write(c,"deferred","left")
        try write(d,"new","right")
        var partial = try preview()
        try check(partial.fastMatches.count == 2 && partial.local["time"]?.digest == partial.remote["time"]?.digest &&
                  samples.last?.read == 19, "different times require checksums")
        partial.skipped = ["deferred"]
        try sync(partial)
        try check(!fm.fileExists(atPath:d.appendingPathComponent("deferred").path),"unchecked stays unchecked")
        pair.settings.exclusions = ["ignored"]
        try fm.removeItem(at:c.appendingPathComponent("ignored"))
        try fm.removeItem(at:c.appendingPathComponent("first"))
        try fm.createSymbolicLink(at:c.appendingPathComponent("first"),withDestinationURL:tmp)
        try sync(preview())
        pair.settings.exclusions = []
        try fm.removeItem(at:c.appendingPathComponent("first"))
        let after = try preview()
        try check(Set(after.changes.map(\.path)) == ["ignored","first"] && after.changes.allSatisfy { $0.action == .deleteRemote },
                  "preserve fast history across exclusions and skipped paths")
        pair.settings.comparison = .full
        try check(try preview().changes.allSatisfy { $0.action == .conflict }, "full mode avoids assuming unverified deletes")
        print("PASS – timestamp differences, filtered and inaccessible paths, partial sync and mode switch")
    }
}
