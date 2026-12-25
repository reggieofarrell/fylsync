// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Use Tests/test-retention.sh. These tests must never access the system Trash.")
#endif
import Darwin
import Foundation

private let fm = FileManager.default
private func check(_ condition: @autoclosure () throws -> Bool, _ failure: String) throws {
    if try !condition() { throw FylSyncError("Retention test failed: " + failure) }
}
private func reject(_ failure: String, _ work: () throws -> Void) throws {
    do { try work() } catch { return }
    throw FylSyncError("Expected rejection of " + failure)
}
private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
private func put(_ data: Data, _ url: URL) throws { try data.write(to: url, options: .atomic) }

@main
enum RetentionTests {
    static func main() {
        do { try run() } catch { print(error.localizedDescription); exit(1) }
    }
    static func run() throws {
        let home = SyncService.home
        let root = home.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("FylSync-retention-"))
        try makePrivate(home)
        let left = root.appendingPathComponent("Project")
        let right = root.appendingPathComponent("Partner")
        try makePrivate(left)
        try makePrivate(right)
        let job = Job(name: "Fixture", local: left.path, remote: right.path, isDrive: false)
        let other = Job(name: "Other", local: right.path, remote: left.path, isDrive: false)
        let vault = SyncService.vault(for: job)
        let trash = home.appendingPathComponent("SimulatedTrash")
        let item = "Audio/clip.wav"
        let data = Data("original data".utf8)
        let stamp = Stamp(digest: sha256(data), size: Int64(data.count), token: "source")
        let sourceStamp = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stamp))
        var number = 0
        func makeRun(_ j: Job, verified: Bool = true, copies: Int = 1) throws -> URL {
            number += 1
            let name = "\(1_700_000_000 + number)-\(UUID().uuidString.prefix(12))"
            let dir = SyncService.vault(for: j).appendingPathComponent(name)
            try makePrivate(dir.appendingPathComponent("Local/Audio"))
            let step: [String: Any] = ["side":"Remote","path":item,"sourceSide":"Local",
                                       "sourcePath":item,"source":sourceStamp]
            let log: [String: Any] = ["phase": verified ? "Verified" : "Stopped", "finished": copies,
                                      "steps":Array(repeating: step, count: copies)]
            try put(JSONSerialization.data(withJSONObject: log), dir.appendingPathComponent("Review.json"))
            try put(data, dir.appendingPathComponent("Local/" + item))
            if copies >= 100 { try put(Data("100".utf8), dir.appendingPathComponent("LastCheckpoint.txt")) }
            return dir
        }
        func eligible() throws -> URL {
            let run = try makeRun(job)
            try Retention.finish(run: run, job: job, keep: nil)
            return run
        }
        func countTrash() throws -> Int { try fm.contentsOfDirectory(atPath: trash.path).count }
        let a = try eligible(), b = try eligible(), c = try makeRun(job, copies: 102)
        try check(exists(a) && exists(b) && !exists(trash), "unlimited retention")
        try reject("zero limit") { try Retention.finish(run: c, job: job, keep: 0) }
        try reject("oversize limit") { try Retention.finish(run: c, job: job, keep: 1001) }
        try reject("different job") { try Retention.finish(run: c, job: other, keep: 1) }
        try Retention.finish(run: c, job: job, keep: 2)
        try check(try !exists(a) && exists(b) && exists(c) && countTrash() == 1, "newest two preserved")
        let otherRun = try makeRun(other)
        try Retention.finish(run: otherRun, job: other, keep: nil)
        let legacy = try makeRun(job), stopped = try makeRun(job, verified: false)
        try reject("stopped journal") { try Retention.finish(run: stopped, job: job, keep: 1) }
        let edit = try eligible(), extra = try eligible(), linked = try eligible(), unsafe = try eligible()
        let changed = edit.appendingPathComponent("Local/" + item)
        try put(Data("changed bytes".utf8), changed)
        let extraFile = extra.appendingPathComponent("Local/.unrelated")
        try put(data, extraFile)
        let link = linked.appendingPathComponent("Local/" + item)
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: changed)
        let hardLink = root.appendingPathComponent("unrelated-hard-link")
        try fm.linkItem(at: unsafe.appendingPathComponent("Local/" + item), to: hardLink)
        let unexpected = try makeRun(job)
        try put(data, unexpected.appendingPathComponent("untouched.bin"))
        try reject("unexpected bytes before registration") {
            try Retention.finish(run: unexpected, job: job, keep: 1)
        }
        let shortcut = vault.appendingPathComponent("1700111222-ABCDEF12-345")
        try fm.createSymbolicLink(at: shortcut, withDestinationURL: otherRun)
        let current = try makeRun(job)
        try Retention.finish(run: current, job: job, keep: 1)
        try check(try countTrash() == 3 && !exists(b) && !exists(c), "expired runs only")
        for saved in [current, legacy, stopped, extraFile, otherRun, changed, link, hardLink, unsafe, shortcut, unexpected] {
            try check(exists(saved), "unsafe run removed " + saved.lastPathComponent)
        }
        try check(try Data(contentsOf: changed) == Data("changed bytes".utf8), "modified data")
        let trashed = try fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
        for old in trashed {
            try check(try Data(contentsOf: old.appendingPathComponent("Local/" + item)) == data, "originals in simulated Trash")
        }
        try Retention.finish(run: current, job: job, keep: 1)
        try check(try countTrash() == 3 && exists(current), "idempotent retention")
        print("PASS – unlimited and finite retention, active and unrelated jobs protected, changed, planted, legacy, stopped and linked runs preserved")
        let parked = home.appendingPathComponent("Parked")
        try fm.moveItem(at: trash, to: parked)
        try fm.createSymbolicLink(at: trash, withDestinationURL: otherRun)
        let final = try makeRun(job)
        try reject("unsafe Trash directory") { try Retention.finish(run: final, job: job, keep: 1) }
        try check(exists(current) && exists(final), "failed Trash restored original folder")
        try fm.removeItem(at: trash)
        try fm.moveItem(at: parked, to: trash)
        try Retention.finish(run: final, job: job, keep: 1)
        try check(try countTrash() == 4 && !exists(current) && exists(final), "safe retry after Trash failure")
        try integrated(root)
        try policies(root)
        try moves(left)
    }

    static func integrated(_ root: URL) throws {
        let left = root.appendingPathComponent("Pair A")
        let right = root.appendingPathComponent("Pair B")
        try makePrivate(left)
        try makePrivate(right)
        var job = Job(name: "Pair", local: left.path, remote: right.path, isDrive: false, settings: SyncSettings(vaultMode: .full))
        let silent: Report = { _,_,_ in }
        func plan() throws -> Plan { try SyncService.compare(job, progress: silent, cancelled: { false }) }
        func sync() throws -> URL {
            var warning: String?
            let run = try SyncService.apply(plan(), resolutions: [:], progress: silent, cancelled: { false }) {
                if let message = $0.warning { warning = message }
            }
            try check(warning == nil, warning ?? "warning")
            return run
        }
        let x = left.appendingPathComponent("x")
        let y = left.appendingPathComponent("y")
        let partner = right.appendingPathComponent("y")
        try put(Data(repeating: 0xbb, count: 2 * 1024 * 1024 + 29), x)
        let original = try sync()
        job.settings.keepRuns = 1
        try fm.moveItem(at: x, to: y)
        try check(try plan().changes.first?.moveFrom == "x", "expected an optimized move")
        let renamed = try sync()
        try check(!exists(original) && exists(renamed.appendingPathComponent("Remote/x")), "move recovery journal")
        try put(Data("from left".utf8), y)
        try put(Data("from right".utf8), partner)
        let conflict = try sync()
        try check(!exists(renamed) && exists(conflict.appendingPathComponent("Local/y")) &&
                  exists(conflict.appendingPathComponent("Remote/y")), "keep both journal")
        try fm.removeItem(at: y)
        let deletion = try sync()
        try check(!exists(conflict) && exists(deletion.appendingPathComponent("Remote/y")), "deletion journal")
        print("PASS – atomic Trash failure recovery, service journals for create, move, keep both and delete")
    }

    static func moves(_ root: URL) throws {
        let disk = try Disk(root.path, cancelled: { false })
        let a = root.appendingPathComponent("before.wav")
        let b = root.appendingPathComponent("Tracks/after.wav")
        let bytes = Data("preserve these bytes".utf8)
        try put(bytes, a)
        let stamp = try disk.scan()["before.wav"]!
        var old = stat(), after = stat()
        try check(stat(a.path, &old) == 0, "initial move inode")
        var checked = false
        let moved = try disk.move("before.wav", to: "Tracks/after.wav", expected: stamp) { checked = true }
        try check(checked && !exists(a) && stat(b.path, &after) == 0 && old.st_ino == after.st_ino, "same inode moved")
        try check(try moved == disk.scan()["Tracks/after.wav"] && moved.digest == stamp.digest, "moved stamp")
        try reject("late destination collision") {
            try disk.move("Tracks/after.wav", to: "before.wav", expected: moved) { try put(Data("late".utf8), a) }
        }
        try check(try Data(contentsOf: a) == Data("late".utf8) && Data(contentsOf: b) == bytes, "late destination preserved")
        try reject("changed source") {
            try disk.move("Tracks/after.wav", to: "edit.wav", expected: moved) { try put(Data("new".utf8), b) }
        }
        try check(try Data(contentsOf: b) == Data("new".utf8) && !exists(root.appendingPathComponent("edit.wav")), "source race")
        try reject("cancelled move") {
            let paused = try Disk(root.path, cancelled: { true })
            try paused.move("Tracks/after.wav", to: "edit.wav", expected: moved, recheck: {})
        }
        let hidden = root.appendingPathComponent("Ignored")
        try makePrivate(hidden)
        try fm.createSymbolicLink(at: hidden.appendingPathComponent("link"), withDestinationURL: b)
        disk.excludes = { name, directory in (directory && name == "Ignored") || (!directory && name == "Tracks/after.wav") }
        try check(try Set(disk.scan().keys) == ["before.wav"], "excluded directory not descended, file skipped")
        print("PASS – exclusive cross-directory move, same inode, source and destination races, cancellation and excluded subtrees")
    }
}

extension RetentionTests {
    static func policies(_ root: URL) throws {
        let a = root.appendingPathComponent("Source"), b = root.appendingPathComponent("Target")
        let external = root.appendingPathComponent("Archive")
        for dir in [a,b,external] { try makePrivate(dir) }
        var job = Job(name:"Policies",local:a.path,remote:b.path,isDrive:false)
        let quiet: Report = { _,_,_ in }
        let live: Cancelled = { false }
        func catalog() throws -> VaultCatalog { try SyncService.vaultContents(job, progress:quiet, cancelled:live) }
        func plan() throws -> Plan { try SyncService.compare(job,progress:quiet,cancelled:live) }
        @discardableResult func sync(_ report:@escaping Report = {_,_,_ in}) throws -> URL {
            var warning: String?
            let result = try SyncService.apply(plan(), resolutions:[:],progress:report,cancelled:live,statistics:{warning = $0.warning})
            try check(warning == nil, warning ?? "unknown")
            return result
        }
        let x = a.appendingPathComponent("first"), y = b.appendingPathComponent("first")
        try check(job.settings.historyMode == .protect,"default protection")
        var legacy = try JSONSerialization.jsonObject(with:JSONEncoder().encode(job)) as! [String:Any]
        var settings = legacy["settings"] as! [String:Any]
        settings.removeValue(forKey:"vaultMode")
        legacy["settings"] = settings
        let old = try JSONDecoder().decode(Job.self,from:JSONSerialization.data(withJSONObject:legacy))
        try check(old.settings.historyMode == .full,"existing history retained")
        for i in 0..<105 { try put(Data([UInt8(i)]), a.appendingPathComponent("item-\(i)")) }
        try put(Data("one".utf8),x)
        try check(try !exists(sync()) && catalog().items.isEmpty, "initial protection removes stage and checkpoint")
        try put(Data("two".utf8),x)
        try put(Data("extra".utf8),b.appendingPathComponent("extra"))
        let first = try sync()
        try check(try exists(first) && catalog().items.map(\.key) == ["Remote/first"],"protect only prior bytes in mixed sync")
        try check(try !exists(first.appendingPathComponent("Local")) && Data(contentsOf:first.appendingPathComponent("Remote/first")) == Data("one".utf8),"prior verified")
        try fm.removeItem(at:y)
        try sync()
        let originals = try catalog()
        try check(originals.items.count == 2 && originals.items[0].deleted && originals.allocated > 0 && originals.bytes == 6,"deletion and usage")
        let review = try SyncService.reviewRestore(originals.items[0], for:job, cancelled:live)
        try SyncService.restore(review,progress:quiet,cancelled:live)
        try check(try Data(contentsOf:x) == Data("two".utf8),"protected restore")
        let stale = try plan()
        job.settings.vaultMode = .off
        job.settings.keepRuns = 1
        try reject("settings changed") { _ = try Session(job,Disk(a.path,cancelled:live),Disk(b.path,cancelled:live),quiet,live).execute(stale,[:]) }
        try check(try !exists(sync()),"off after restore")
        try put(Data("replaced".utf8),x)
        try check(try !exists(sync()) && Data(contentsOf:y)==Data(contentsOf:x),"off replace")
        try fm.removeItem(at:x)
        try check(try !exists(sync()) && !exists(y),"off delete")
        let nested = a.appendingPathComponent("group/mix/track")
        try makePrivate(nested.deletingLastPathComponent())
        try put(Data("test".utf8),nested)
        try check(try !exists(sync()),"off nested create")
        try fm.moveItem(at:nested,to:x)
        try check(try plan().changes.first?.moveFrom != nil && !exists(sync()),"off rename")
        try put(Data("left".utf8),x)
        try put(Data("right".utf8),y)
        try check(try !exists(sync()) && plan().changes.isEmpty,"off keep both")
        try check(try catalog().runs == originals.runs,"off preserves existing history and ignores limits")
        var stopped = false
        try put(Data("change".utf8),x)
        try reject("off cancellation") {
            _ = try SyncService.apply(plan(),resolutions:[:],progress:{message,_,_ in
                if message.hasPrefix("Applying") { stopped = true }
            },cancelled:{stopped})
        }
        try check(try stopped && plan().interrupted && catalog().unavailable == 1,"interrupted copies preserved")
        try check(try !exists(sync()) && plan().changes.isEmpty,"off verified retry")
        try reject("cancel clearing") { try SyncService.clearVault(job,runs:originals.runs,cancelled:{true}) }
        try reject("changed clear selection") { try SyncService.clearVault(job,runs:originals.runs.union(["absent"]),cancelled:live) }
        try check(try catalog().items == originals.items,"clear declined on stale runs")
        try SyncService.clearVault(job,runs:originals.runs,cancelled:live)
        try check(try catalog().items.isEmpty && catalog().unavailable == 1 && plan().changes.isEmpty,"clear preserves interrupted and working copies")
        job.settings.vaultMode = .full
        job.settings.keepRuns = nil
        job.settings.vaultLocation = try SyncService.location(a)
        try reject("vault overlap") { _ = try plan() }
        job.settings.vaultLocation = try SyncService.location(external)
        let originalJob = job
        try check(try JSONDecoder().decode(Job.self,from:JSONEncoder().encode(job)) == originalJob,"location persisted")
        try put(Data("alpha".utf8),x)
        let older = try sync()
        try check(try older.path.hasPrefix(external.path + "/") && catalog().items.count == 2,"custom full history")
        job.settings.maxVaultBytes = 10
        try put(Data("beta".utf8),x)
        let newer = try sync()
        try check(try !exists(older) && exists(newer) && catalog().bytes == 9,"size limit")
        job.settings.keepDays = 1
        try Retention.enforce(job,now:Date().addingTimeInterval(90000))
        try check(try !exists(newer) && catalog().items.isEmpty,"age limit")
        job.settings.maxVaultBytes = 1
        try put(Data("large".utf8),x)
        try check(try !exists(sync()) && plan().changes.isEmpty,"oversized run moved to Trash")
        job.settings.vaultMode = .off
        try put(Data("last".utf8),x)
        try check(try !exists(sync()),"off custom folder")
        let saved = external.appendingPathExtension("saved")
        try fm.moveItem(at:external,to:saved)
        try reject("detached vault") { _ = try plan() }
        try check(!exists(external),"missing folder never recreated")
        try makePrivate(external)
        try reject("different vault at same path") { _ = try catalog() }
        try fm.removeItem(at:external)
        try fm.createSymbolicLink(at:external,withDestinationURL:saved)
        try reject("symlink vault") { _ = try plan() }
        try fm.removeItem(at:external)
        try fm.moveItem(at:saved,to:external)
        try check(try plan().changes.isEmpty,"same vault reconnected")
        // A late edit to staging must survive cleanup, even if the destinations agree.
        try put(Data("edited".utf8), x)
        let vault = SyncService.vault(for: job)
        var touched: URL?, warning: String?
        let injected = Data("unexpected".utf8)
        let run = try SyncService.apply(plan(), resolutions: [:], progress: { title,_,_ in
            guard title == "Verifying local files",
                  let paths = try? fm.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil),
                  let current = paths.first(where: { exists($0.appendingPathComponent("Local/first")) }) else { return }
            let file = current.appendingPathComponent("Local/first")
            if (try? put(injected, file)) != nil { touched = file }
        }, cancelled: live, statistics: { warning = $0.warning })
        try check(try touched?.path == run.appendingPathComponent("Local/first").path && warning != nil &&
                  Data(contentsOf: run.appendingPathComponent("Local/first")) == injected &&
                  plan().changes.isEmpty, "tampered staging preserved after commit")
        var other = job
        other.local = external.path
        other.settings.vaultLocation = nil
        try reject("cross-pair overlap") { try SyncService.checkSeparation([other,job]) }
        let missing = root.appendingPathComponent("Missing")
        try reject("staging cannot recreate a missing parent") {
            try makePrivate(missing.appendingPathComponent("Vault/child"), within: missing.path)
        }
        try check(!exists(missing), "staging stayed within selected folder")
        print("PASS – Off, protect, full, mixed changes, restore, limits, usage, clear, cancellation, tamper, location and migration")
    }
}
