// Run via test-model.sh. Exercises the same asynchronous controller used by the GUI.
// Uses temporary regular files. No Drive requests, Keychain access or real library.
#if FYLSYNC_TESTS
import Foundation

private let files = FileManager.default
private var checks = 0

func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    guard try condition() else { throw FylSyncError("Controller test failed: " + label) }
    checks += 1
}

@main
@MainActor
struct ModelTests {
    static func settle(_ model: FylSyncModel, sheet: FylSyncSheet? = nil) async throws {
        let start = Date()
        while model.busy {
            guard Date().timeIntervalSince(start) < 30 else { throw FylSyncError("Controller timeout") }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        try check(model.work == nil && model.sheet == sheet, "controller returns to idle state")
    }

    static func preview(_ model: FylSyncModel) async throws -> Plan {
        model.compare()
        try check(model.work?.scan?.stage == .preparing && model.work?.scan?.fraction == nil,
                  "comparison starts with an indeterminate bar")
        try check(model.busy && !model.canApply, "only one operation can run at a time")
        try await settle(model)
        guard let plan = model.plan else { throw FylSyncError(model.error ?? "Comparison failed") }
        return plan
    }

    static func commit(_ model: FylSyncModel) async throws {
        try check(model.canApply, "plan ready for review")
        model.sheet = .confirm
        model.apply(ReviewConsent(reviewedRecovery: true, reviewedReplacements: true))
        try await settle(model)
        try check(model.plan == nil && model.resolutions.isEmpty, "consumed review and conflict choices")
        try check(model.completed?.success == true, model.error ?? "sync completed")
    }

    static func testDriveUI(_ model: FylSyncModel, library: URL) async throws {
        let demo = FylSyncModel(demo: true)
        demo.sheet = .drive
        try check(demo.prepareDriveTest("Empty") == nil && !demo.busy, "demo diagnostic disabled")
        let saved = Job(name: "Fake Drive", local: "/unused", remote: "https://drive.google.com/drive/folders/Saved", isDrive: true)
        model.addOrRename(saved)
        let before = try Data(contentsOf: library)
        model.sheet = .drive
        try check(model.prepareDriveTest("Empty") == nil, "disconnected diagnostic disabled")
        let link = "https://drive.google.com/drive/folders/Empty?resourcekey=secret"
        model.simulateDrive { input, advanced, peer, progress, _ in
            guard !advanced, !peer, input == link else { throw FylSyncError("Wrong diagnostic target") }
            progress("Simulated transfer",1,1)
        }
        try check(model.prepareDriveTest("") == nil && model.prepareDriveTest("not a link") == nil, "explicit folder required")
        try check(model.prepareDriveTest("root") == nil, "root inadmissible")
        try check(model.prepareDriveTest("Saved") == nil && model.driveTestResult?.succeeded == false, "saved pair excluded")
        guard let target = model.prepareDriveTest("  " + link + "  ") else { throw FylSyncError("No target") }
        try check(target.id == "Empty" && !model.busy && model.driveTestResult == nil, "review without execution")
        model.sheet = nil
        model.runConfirmedDriveTest(target)
        try check(!model.busy, "no test after closing settings")
        model.sheet = .drive
        model.runConfirmedDriveTest(target)
        try check(model.busy && model.prepareDriveTest("Another") == nil, "single diagnostic at a time")
        try await settle(model, sheet: .drive)
        try check(model.driveTestResult?.succeeded == true, "simulated test passed")
        guard let advanced = model.prepareDriveTest(link, advanced: true) else { throw FylSyncError("No transfer test target") }
        try check(advanced.advanced && !model.busy, "advanced test needs separate confirmation")
        model.simulateDrive { input, transfer, peer, _, _ in
            guard input == link && transfer && !peer else { throw FylSyncError("Wrong test route") }
        }
        model.runConfirmedDriveTest(advanced)
        try await settle(model, sheet: .drive)
        try check(model.driveTestResult?.message.contains("Transfer test passed") == true, "advanced test used selected test route")
        try check(model.prepareDriveTest(link, secondAccount: true) == nil, "basic test cannot use second account")
        guard let secondAccount = model.prepareDriveTest(link, advanced: true, secondAccount: true) else {
            throw FylSyncError("No two-account target")
        }
        try check(!model.busy && secondAccount.secondAccount, "no automatic sign-in for two-account test")
        model.simulateDrive { input, transfer, peer, _, _ in
            guard transfer && peer && input == link else { throw FylSyncError("Missing explicit two-account test selection") }
        }
        model.runConfirmedDriveTest(secondAccount)
        try await settle(model, sheet: .drive)
        try check(model.driveTestResult?.message.contains("two accounts") == true, "two-account test status")
        model.simulateDrive { _,_,_,_,_ in throw FylSyncError("Simulated stale write failure") }
        model.runConfirmedDriveTest(target)
        try await settle(model, sheet: .drive)
        try check(model.driveTestResult?.succeeded == false && model.driveTestResult?.message.contains("may remain") == true,
                  "failed diagnostic warns about partial effects")
        model.simulateDrive { _,_,_,_,cancelled in
            for _ in 0..<10 {
                if cancelled() { throw CancellationError() }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        model.runConfirmedDriveTest(target)
        model.cancel()
        try await settle(model, sheet: .drive)
        try check(model.driveTestResult?.succeeded == false && model.driveTestResult?.message.contains("cancelled") == true,
                  "cancelled diagnostic reports incomplete test")
        try check(try Data(contentsOf: library) == before && model.records.isEmpty, "test target never saved")
        model.sheet = nil
        model.remove()
    }

    static func testWriteSizes() throws {
        func stamp(_ size: Int64) -> Stamp { Stamp(digest: "mock", size: size, token: "test") }
        try check(fileSize(0) == "0 bytes" && fileSize(-1) == "Unknown", "invalid and empty byte counts")
        var large = WriteSize()
        large.include(stamp(.max))
        try check(large.bytes == Int64.max && !large.label.isEmpty, "maximum 64-bit file size")
        large.include(stamp(1))
        large.include(stamp(2))
        try check(large.bytes == nil && large.label == "Unknown", "aggregate size overflow stays unknown")
        let edits = [
            Change(path: "A", action: .conflict, local: stamp(8_000_000_000), remote: stamp(4_000_000_000)),
            Change(path: "B", action: .deleteLocal, local: stamp(99_000_000_000), remote: nil),
            Change(path: "C", action: .download, local: nil, remote: stamp(2_000_000_000)),
            Change(path: "D", action: .upload, local: stamp(5_000_000_000), remote: stamp(7_000_000_000)),
            Change(path: "E", action: .conflict, local: nil, remote: stamp(1_000_000_000))
        ]
        let plan = Plan(job: DemoLibrary.studio, changes: edits, local: [:], remote: [:], token: "", initial: false)
        let both = ReviewCounts(plan, [:])
        try check(both.leftOnly == 1 && both.rightOnly == 2,"count single-sided files")
        try check(edits.filter { ReviewFilter.leftOnly.includes($0, resolution: .keepBoth) }.map { $0.path } == ["B"],"left only includes deletion")
        try check(edits.filter { ReviewFilter.rightOnly.includes($0, resolution: .keepLocal) }.map { $0.path } == ["C","E"],"right only includes conflict")
        var move = edits[2]
        move.moveFrom = "old"
        try check(!ReviewFilter.rightOnly.includes(move, resolution: .keepBoth),"rename is not a one-sided file")
        try check(both.leftSize.bytes == 7_000_000_000 && both.rightSize.bytes == 17_000_000_000,
                  "keep both counts siblings on each side and includes restored files")
        let chosen = ReviewCounts(plan, ["A":.keepRemote, "E":.keepLocal])
        try check(chosen.leftSize.bytes == 6_000_000_000 && chosen.rightSize.bytes == 5_000_000_000,
                  "totals follow conflict selection and exclude deletions")
    }

    static func testSelectionAndSettings(_ root: URL) async throws {
        let a = root.appendingPathComponent("A"), b = root.appendingPathComponent("B")
        for dir in [a,b] { try files.createDirectory(at: dir, withIntermediateDirectories: false) }
        func write(_ dir: URL, _ path: String, _ contents: String) throws {
            let item = dir.appendingPathComponent(path)
            try files.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: item)
        }
        func exists(_ dir: URL, _ path: String) -> Bool {
            files.fileExists(atPath: dir.appendingPathComponent(path).path)
        }
        let job = Job(name: "Rules", local: a.path, remote: b.path, isDrive: false)
        let model = FylSyncModel(demo: false)
        model.addOrRename(job)
        try write(a, "One.wav", "one")
        try write(a, "Two.wav", "two")
        try write(a, "Project/Backup/Set.als", "backup")
        try write(a, "Project/One.wav.asd", "analysis")
        try write(a, "Temp/cache.bin", "scratch")
        let unfiltered = try await preview(model)
        try check(unfiltered.changes.count == 5, "presets are opt-in")
        model.sheet = .settings
        var settings = SyncSettings(vaultMode: .full)
        settings.comparison = .fast
        settings.exclusions = ["*.asd", "Backup/", "/Temp/**"]
        settings.keepRuns = 1
        try model.saveSettings(settings, for: job)
        try check(model.plan == nil && model.sheet == nil && model.resolutions.isEmpty, "changing settings invalidates preview")
        let reopened = FylSyncModel(demo: false)
        try check(reopened.job?.settings == settings, "exclusions and retention persisted")
        let filtered = try await preview(model)
        try check(filtered.changes.count == 2, "exclusions apply to both presets and user patterns")
        model.selectChanges(.none)
        try check(!model.canApply && model.plan?.selectedCount == 0, "none selected prevents even initial sync")
        model.selectChanges(.all)
        try check(model.plan?.selectedCount == 2, "restore selection")
        model.selectChanges(.include(["One.wav"], false))
        try check(model.plan?.selectedChanges.first?.path == "Two.wav", "toggle one")
        model.selectChanges(.only(["One.wav"]))
        try check(model.plan?.selectedCount == 1 && ReviewCounts(model.plan!, [:]).rightSize.bytes == 3, "only results updates counts")
        model.sheet = .confirm
        model.apply()
        try check(!model.busy && model.sheet == .confirm, "retention requires explicit confirmation")
        model.apply(ReviewConsent(reviewedRetention: true))
        try await settle(model)
        try check(model.completed?.partial == true && model.completed?.details.contains("unchecked") == true, "partial record")
        try check(exists(b,"One.wav") && !exists(b,"Two.wav") && !exists(b,"Project"), "only selected paths applied")
        try files.moveItem(at: a.appendingPathComponent("One.wav"), to: a.appendingPathComponent("Moved.wav"))
        let moves = try await preview(model)
        try check(moves.changes.first(where: { $0.path == "Moved.wav" })?.moveFrom == "One.wav", "move is one row")
        model.selectChanges(.include(["Moved.wav"], false))
        try check(ReviewCounts(model.plan!, [:]).moves == 0 && model.plan?.selectedCount == 1, "skip entire move")
        model.sheet = .confirm
        model.apply(ReviewConsent(reviewedRetention: true))
        try await settle(model)
        try check(exists(b,"One.wav") && !exists(b,"Moved.wav") && exists(b,"Two.wav"), "skipping one move leaves both paths intact")
        let trash = SyncService.home.appendingPathComponent("SimulatedTrash")
        try check(try !files.contentsOfDirectory(atPath: trash.path).isEmpty, "verified run moved to simulated Trash")
        let again = try await preview(model)
        try check(ReviewCounts(again, [:]).moves == 1, "unchecked move reappears")
        model.sheet = .confirm
        model.apply(ReviewConsent(reviewedRetention: true))
        try await settle(model)
        try check(exists(b,"Moved.wav") && !exists(b,"One.wav"), "approved move handled together")
        try write(b, "Right.txt", "right")
        settings.mode = .update
        settings.keepRuns = nil
        model.sheet = .settings
        try model.saveSettings(settings, for: model.job!)
        let update = try await preview(model)
        try check(update.ignoredCount == 1 && update.skippedSummary != nil && update.changes.isEmpty, "update explicitly reports ignored differences")
        settings.mode = .mirror
        model.sheet = .settings
        try model.saveSettings(settings, for: model.job!)
        let mirror = try await preview(model)
        try check(ReviewCounts(mirror, [:]).deleteRight == 1, "mirror shows destination deletion")
        settings.reverse = true
        model.sheet = .settings
        try model.saveSettings(settings, for: model.job!)
        let reverse = try await preview(model)
        try check(reverse.changes.first?.action == .download, "reverse mirror changes direction")
        settings.mode = .custom
        settings.rightOnly = .ask
        model.sheet = .settings
        try model.saveSettings(settings, for: model.job!)
        let custom = try await preview(model)
        try check(custom.changes.first?.action == .conflict, "custom ask requests review")
        var bad = settings
        bad.exclusions = ["A**B"]
        model.sheet = .settings
        do {
            try model.saveSettings(bad, for: model.job!)
            throw FylSyncError("Invalid settings accepted")
        } catch {
            try check(model.job?.settings == settings && model.plan != nil, "invalid settings leave preview and settings unchanged")
        }
        model.sheet = nil
        // Obstruct only this synthetic pair's receipt folder to exercise a
        // post-commit warning arriving immediately after the last progress event.
        let receipts = SyncService.home.appendingPathComponent("Retention/" + job.id.uuidString)
        try files.moveItem(at: receipts, to: root.appendingPathComponent("testReceipts"))
        try Data("blocked".utf8).write(to: receipts)
        try await commit(model)
        try check(model.completed?.success == true && model.completed?.warning != nil,
                  "cleanup failure survives verification and progress throttling")
        try check(FylSyncModel(demo: false).records.first?.warning != nil, "cleanup warning persisted")
        model.remove()
        let stats = TransferStats(bytesPerSecond: 2_400_000, remainingSeconds: 88)
        try check(stats.rateLabel.hasSuffix("/s") && stats.remainingLabel == "1m 28s", "live speed and ETA formatting")
        let unknown = TransferStats(bytesPerSecond: .infinity, remainingSeconds: .nan)
        try check(unknown.remainingLabel == "Estimating…" && unknown.rateLabel == "—", "unknown statistics are safe")
    }

    static func testVaultControls(_ root: URL) async throws {
        let a = root.appendingPathComponent("Source"), b = root.appendingPathComponent("Destination")
        let archive = root.appendingPathComponent("Archive")
        for dir in [a,b,archive] { try files.createDirectory(at: dir, withIntermediateDirectories: false) }
        let job = Job(name: "Vault", local: a.path, remote: b.path, isDrive: false)
        let model = FylSyncModel(demo: false)
        model.addOrRename(job)
        var settings = SyncSettings(vaultMode: .off)
        settings.vaultLocation = try SyncService.location(archive)
        model.sheet = .settings
        try model.saveSettings(settings, for: job)
        try check(FylSyncModel(demo: false).job?.settings == settings, "off and custom folder persisted")
        let source = a.appendingPathComponent("test")
        try Data("alpha".utf8).write(to: source)
        _ = try await preview(model)
        try await commit(model)
        try check(model.completed?.vault == nil && model.completed?.warning == nil, "no stale folder for off")
        settings.vaultMode = .protect
        settings.keepDays = 7
        settings.maxVaultBytes = 1_000_000
        model.sheet = .settings
        try model.saveSettings(settings, for: model.job!)
        try Data("beta".utf8).write(to: source)
        _ = try await preview(model)
        model.sheet = .confirm
        model.apply(ReviewConsent(reviewedReplacements: true))
        try check(!model.busy && model.sheet == .confirm, "age and size limits require consent")
        model.apply(ReviewConsent(reviewedReplacements: true, reviewedRetention: true))
        try await settle(model)
        try check(model.completed?.vault != nil && model.completed?.warning == nil, "replacement saved")
        model.openVault()
        try await settle(model, sheet: .vault)
        try check(model.vault.bytes == 5 && model.vault.items.count == 1 && !model.vault.incomplete, "usage for prior copy")
        model.clearVault(job, runs: model.vault.runs)
        model.clearVault(model.job!, runs: ["wrong"])
        try check(!model.busy, "ignore stale clear request")
        model.clearVault(model.job!, runs: model.vault.runs)
        try await settle(model, sheet: .vault)
        try check(model.vaultError == nil && model.vault.items.isEmpty && model.vault.allocated == 0, "clear refreshes catalog")
        model.sheet = nil
        model.remove()
    }

    static func testBulkConflicts(_ root: URL) async throws {
        let left = root.appendingPathComponent("BatchLeft"), right = root.appendingPathComponent("BatchRight")
        for dir in [left,right] { try files.createDirectory(at: dir, withIntermediateDirectories: false) }
        func put(_ dir: URL, _ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        func read(_ dir: URL, _ name: String) -> String? {
            try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        }
        let names = ["A","B","C","Unchecked","OnlyLeft","OnlyRight"]
        let job = Job(name:"Batch",local:left.path,remote:right.path,isDrive:false)
        let original = FylSyncModel(demo:false)
        original.addOrRename(job)
        for name in names { try put(left,name,"original-" + name) }
        _ = try await preview(original)
        try await commit(original)
        for name in names {
            try put(left,name,"local-" + name)
            try put(right,name,"remote-" + name)
        }
        try files.removeItem(at:left.appendingPathComponent("OnlyRight"))
        try files.removeItem(at:right.appendingPathComponent("OnlyLeft"))
        try put(left,"Plain","upload")
        let old = try await preview(original)
        try check(ReviewCounts(old,[:]).keepBoth == 4,"older pairs still default to keep both")
        var settings = job.settings
        settings.defaultConflictAction = .keepLocal
        original.sheet = .settings
        try original.saveSettings(settings,for:job)
        let model = FylSyncModel(demo:false)
        model.select(job.id)
        let plan = try await preview(model)
        let counts = ReviewCounts(plan,[:])
        try check(plan.job.settings.defaultConflictAction == .keepLocal && plan.token != old.token,"preference survives restart, invalidates old comparison")
        try check(counts.conflicts == 6 && counts.replaceRight == 4 && counts.keepBoth == 0 && counts.deletes == 0,"preferred local version, missing files restored")
        try check(plan.changes.filter { ReviewFilter.conflict.includes($0,resolution:.keepLocal) }.count == 6,"conflicts stay visible")
        try check(UsageTarget.sync(plan,[:]).contains { $0.url == right.appendingPathComponent("A") && $0.changesFile },"usage check follows default")
        model.selectChanges(.none)
        model.reviewConflicts(visible:Set(names))
        try check(model.sheet == nil && model.conflictBatch == nil,"no unchecked batch")
        model.selectChanges(.all)
        model.selectChanges(.include(["Unchecked"],false))
        model.resolutions["B"] = .keepBoth
        model.resolutions["Unchecked"] = .keepRemote
        let single = model.resolutions
        let visible: Set<String> = ["A","B","Plain","Unchecked","unrelated"]
        model.reviewConflicts(visible:visible)
        let cancelled = model.conflictBatch!
        try check(Set(cancelled.items.map(\.path)) == ["A","B"] && cancelled.allChecked.count == 5,"scope excludes ordinary, skipped and filtered rows")
        model.sheet = nil
        try check(model.conflictBatch == nil && model.resolutions == single,"cancel preserves choices")
        model.reviewConflicts(visible:visible)
        let current = model.conflictBatch!
        model.resolveConflicts(cancelled.id, choices:[.both:.keepRemote])
        try check(model.resolutions == single && model.sheet == .conflicts,"ignore stale sheet")
        model.resolveConflicts(current.id, choices:[.both:.keepRemote])
        try check(model.canUndoBatch && model.resolutions == ["A":.keepRemote,"B":.keepRemote,"Unchecked":.keepRemote],"current results only, existing row choices replaced")
        try check(read(left,"A") == "local-A" && read(right,"B") == "remote-B" && !model.busy,"batch never syncs immediately")
        model.undoBatch()
        try check(model.resolutions == single && !model.canUndoBatch,"undo restores exact individual choices")
        model.reviewConflicts(visible:[])
        let all = model.conflictBatch!
        try check(all.items.isEmpty && all.edits([.both:.keepRemote]).isEmpty,"empty results never silently expand")
        try check(all.edits([.localOnly:.keepLocal,.remoteOnly:.keepRemote],includeHidden:true).isEmpty,"invalid missing-side actions ignored")
        model.resolveConflicts(all.id,choices:[.both:.keepRemote,.localOnly:.keepRemote],includeHidden:true)
        let updated = ReviewCounts(model.plan!,model.resolutions)
        try check(updated.replaceLeft == 3 && updated.deleteLeft == 1 && updated.deleteRight == 0 && updated.conflicts == 5,"all checked including filtered conflicts, deletion only on explicit choice")
        try check(model.plan?.skipped == ["Unchecked"] && model.resolutions["Plain"] == nil,"nonconflicts and checkboxes stay intact")
        model.sheet = .confirm
        model.apply()
        try check(!model.busy && model.sheet == .confirm && read(left,"OnlyLeft") != nil,"destructive sync consent still required")
        model.sheet = nil
        model.resolutions["A"] = .keepLocal
        try check(!model.canUndoBatch,"later row edit supersedes undo")
        try await commit(model)
        try check(read(right,"A") == "local-A" && read(left,"B") == "remote-B" && read(left,"C") == "remote-C","bulk plus per-file override executed")
        try check(read(left,"OnlyLeft") == nil && read(left,"OnlyRight") == "remote-OnlyRight","explicit delete and default restore")
        try check(read(left,"Unchecked") == "local-Unchecked" && read(right,"Unchecked") == "remote-Unchecked" && read(right,"Plain") == "upload","skips and ordinary transfer preserved")
        let next = try await preview(model)
        try check(next.changes.count == 1 && ReviewCounts(next,model.resolutions).replaceRight == 1,"bulk choices expire, preference persists")
        settings.defaultConflictAction = .keepRemote
        model.sheet = .settings
        try model.saveSettings(settings, for: next.job)
        let remote = try await preview(model)
        try check(ReviewCounts(remote,[:]).replaceLeft == 1,"prefer right")
        try await commit(model)
        try check(read(left,"Unchecked") == "remote-Unchecked","preferred right executed")
        model.remove()
        let sample = Change(path:"single",action:.conflict,local:plan.local["A"],remote:plan.remote["A"])
        let rows = (0..<10000).map { Change(path:"Set/\($0)",action:.conflict,local:sample.local,remote:sample.remote) }
        let many = Plan(job:plan.job,changes:rows,local:[:],remote:[:],token:"large",initial:false)
        let bulk = ConflictBatch(plan:many,visible:Set(rows.map(\.path)),resolutions:[:])!
        try check(bulk.edits([.both:.keepBoth]).count == rows.count && bulk.edits([.both:.keepLocal]).isEmpty,"10,000 conflict choices and no-ops")
    }

    static func testUpdates() async throws {
        let suite = "org.fylsync.tests." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        func release(_ tag: String, draft: Bool = false, preview: Bool = false, url: String? = nil) -> FylSyncRelease {
            let file = "FylSync-" + tag.dropFirst() + ".dmg"
            return FylSyncRelease(tag_name: tag, prerelease: preview, draft: draft, assets: [
                .init(name: file, browser_download_url: url ?? FylSyncRelease.releases + "/download/" + tag + "/" + file)
            ])
        }
        for bad in [release("v1.0.0",draft:true),release("v1.0.0",preview:true),release("v1.0.0",url:"https://example.org"),
                    release("v2.0"),release("v02.0.0"),release("v0.9.0/../main"),release("v1.0.0-beta"),release("v-1.0.0")] {
            try check((try? bad.newer(than:"0.9.0")) == nil,"reject untrusted update")
        }
        let newer = release("v0.10.0")
        try check(try newer.newer(than:"0.9.9") == "0.10.0","numeric order")
        try check(try newer.newer(than:"0.10.0") == nil && newer.newer(than:"1.0.0") == nil,"no downgrade")
        var calls = 0
        var offline = false
        let checker = UpdateChecker(defaults:store, installed:"0.9.0") {
            calls += 1
            if offline { throw URLError(.notConnectedToInternet) }
            return newer
        }
        let now = Date()
        checker.automatic = false
        await checker.check(now:now)
        try check(calls == 0 && !UpdateChecker(defaults:store).automatic,"opt out persists")
        checker.automatic = true
        await checker.check(now:now)
        try check(calls == 1 && checker.notice?.page?.absoluteString == FylSyncRelease.releases + "/tag/v0.10.0","update notice")
        checker.notice = nil
        await checker.check(now:now.addingTimeInterval(86399))
        try check(calls == 1,"daily limit")
        await checker.check(now:now.addingTimeInterval(86400))
        try check(calls == 2 && checker.notice == nil,"do not repeat release notice")
        checker.automatic = false
        await checker.check(manual:true)
        try check(calls == 3 && checker.notice != nil,"manual override")
        checker.notice = nil
        offline = true
        checker.automatic = true
        await checker.check(now:now.addingTimeInterval(90000))
        try check(calls == 4 && checker.notice == nil,"quiet automatic failure")
        await checker.check(manual:true)
        try check(calls == 5 && checker.notice?.page?.absoluteString == FylSyncRelease.releases,"manual error")
    }

    static func main() async throws {
        try await testUpdates()
        if CommandLine.arguments.contains("--hold-file") { FileHolder.serve() }
        try testWriteSizes()
        let parent = SyncService.home.deletingLastPathComponent()
        precondition(parent.lastPathComponent.hasPrefix("FylSync-controller-"))
        let left = parent.appendingPathComponent("Left", isDirectory: true)
        let right = parent.appendingPathComponent("Right", isDirectory: true)
        for root in [left,right] { try files.createDirectory(at: root, withIntermediateDirectories: false) }
        let filename = "Track.als"
        let a = left.appendingPathComponent(filename), b = right.appendingPathComponent(filename)
        func put(_ url: URL, _ text: String) throws { try Data(text.utf8).write(to: url, options: .atomic) }
        func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
        let job = Job(name: "Song", local: left.path, remote: right.path, isDrive: false)
        let library = SyncService.home.appendingPathComponent("library.json")

        let demo = FylSyncModel(demo: true)
        demo.sheet = .confirm
        demo.apply()
        try check(!demo.busy && !demo.canApply && !files.fileExists(atPath: library.path), "demo isolated")
        let model = FylSyncModel(demo: false)
        try check(model.idle && model.jobs.isEmpty, "fresh library")
        model.addOrRename(job)
        try check(model.job == job && files.fileExists(atPath: library.path), "saved job")
        let incompatible = left.appendingPathComponent("Link")
        try files.createSymbolicLink(at:incompatible,withDestinationURL:parent)
        let savedLibrary = try Data(contentsOf:library)
        model.scanCompatibility()
        try await settle(model,sheet:.compatibility)
        try check(model.compatibilityReport?.metadataOnly == true && model.compatibilityReport?.issues.first?.path == "Link"
                  && model.plan == nil && !model.canApply && model.records.isEmpty, "metadata scan produces only a report")
        model.sheet = nil
        let skippedPlan = try await preview(model)
        try check(skippedPlan.isPartial && !model.canApply && skippedPlan.issues.count == 1,"no all-clear or save for skipped-only comparison")
        model.reviewIssues()
        try check(model.sheet == .compatibility && model.compatibilityReport?.metadataOnly == false,"review skipped items")
        model.sheet = nil
        try check(try Data(contentsOf:library) == savedLibrary,"report did not change the library")
        try files.removeItem(at:incompatible)
        model.scanCompatibility()
        try await settle(model,sheet:.compatibility)
        try check(model.plan == nil && model.compatibilityReport?.issues.isEmpty == true, "new scan replaces stale comparison")
        model.sheet = nil
        let initial = try await preview(model)
        try check(initial.changes.isEmpty && initial.initial && ReviewCounts(initial, [:]).warning(initial) != nil,
                  "empty baseline requires review")
        model.apply()
        try check(!model.busy && model.records.isEmpty, "no apply without confirmation")
        try await commit(model)
        _ = try await preview(model)
        try check(!model.canApply, "no changes after baseline")

        try put(a, "version 1")
        model.compare()
        model.select(nil)
        model.cancel()
        try await settle(model)
        try check(model.job == job && model.plan == nil && !files.fileExists(atPath:b.path), "cancel compare")
        let upload = try await preview(model)
        try check(upload.changes.first?.action == .upload, "initial copy right")
        model.sheet = .confirm
        model.apply()
        model.cancel()
        try await settle(model)
        try check(model.plan == nil && model.records.first?.success == false && !files.fileExists(atPath:b.path),
                  "immediate cancellation stops the transfer")
        _ = try await preview(model)
        try await commit(model)
        try check(try read(b) == "version 1", "real local transfer")
        try put(a,"left edit")
        try put(b,"right edit")
        let conflict = try await preview(model)
        let counts = ReviewCounts(conflict, model.resolutions)
        try check(counts.conflicts == 1 && counts.keepBoth == 1 && counts.replaceRight == 1, "default conflict summary")
        try check(!ReviewConsent().permits(conflict, counts: counts), "replacement needs confirmation")
        try check(ReviewConsent(reviewedReplacements: true).permits(conflict, counts: counts),
                  "replacement review is separate from file use")
        try await commit(model)
        let sibling = try files.contentsOfDirectory(atPath:left.path).first { $0.hasPrefix("Track (Remote ") }
        try check(try read(b) == "left edit" && sibling != nil, "keep both creates a sibling")
        for root in [left,right] {
            try check(try read(root.appendingPathComponent(sibling!)) == "right edit", "both copies retain right version")
        }

        for choice in [Resolution.keepRemote, .keepLocal] {
            try put(a,"choose left \(choice)")
            try put(b,"choose right \(choice)")
            let proposal = try await preview(model)
            model.resolutions[filename] = choice
            let tally = ReviewCounts(proposal, model.resolutions)
            try check(tally.replaces == 1 && tally.keepBoth == 0 && tally.replaceLeft == (choice == .keepRemote ? 1 : 0),
                      "overwrite summary tracks resolution")
            try await commit(model)
            let expected = choice == .keepRemote ? "choose right \(choice)" : "choose left \(choice)"
            try check(try read(a) == expected && read(b) == expected, "chosen conflict resolution")
        }

        try files.removeItem(at:a)
        try put(b,"changed after deletion")
        let missing = try await preview(model)
        try check(ReviewCounts(missing, [:]).deletes == 0, "default restores surviving file")
        model.resolutions[filename] = .keepLocal
        let remove = ReviewCounts(missing, model.resolutions)
        try check(remove.deleteRight == 1 && remove.warning(missing) != nil, "deletion and mass warning match choices")
        try await commit(model)
        try check(!files.fileExists(atPath:b.path), "explicit delete applied")
        let recovery = model.records[0].vault!.appendingPathComponent("Remote/" + filename)
        try check(try read(recovery) == "changed after deletion", "recovery available in history")
        _ = try await preview(model)
        model.openVault()
        try await settle(model, sheet:.vault)
        guard let version = model.vault.items.first(where: { $0.deleted && $0.remote && $0.path == filename }) else {
            throw FylSyncError("Deleted version missing from vault")
        }
        model.reviewRestore(version)
        try await settle(model, sheet:.vault)
        let restore = model.restorePlan!
        model.backToVault()
        model.restore(restore)
        try check(!model.busy && !files.fileExists(atPath:a.path), "restore needs an active confirmation")
        model.reviewRestore(version)
        try await settle(model, sheet:.vault)
        model.restore(restore)
        try await settle(model)
        try check(try model.completed?.title == "File restored" && model.plan == nil &&
                  read(a) == "changed after deletion" && read(recovery) == read(a) &&
                  !files.fileExists(atPath:b.path), "restoring from right is local and clears stale previews")
        try put(a,"before review")
        _ = try await preview(model)
        try put(a,"after review")
        model.sheet = .confirm
        model.apply()
        try await settle(model)
        try check(model.error != nil && model.plan == nil && model.records[0].success == false, "failed sync invalidates review")
        try check(!files.fileExists(atPath:b.path), "stale review does not transfer")

        // Stop after the first actual write. The engine now has a recovery copy,
        // but the comparison that preceded the transfer is still the last verified one.
        let beforeStop = try await preview(model)
        var cancelledAfterWrite = false
        do {
            _ = try SyncService.apply(beforeStop, resolutions: [:], progress: { _,_,_ in },
                                      cancelled: { files.fileExists(atPath: b.path) })
        } catch { cancelledAfterWrite = true }
        try check(try cancelledAfterWrite && read(b) == "after review", "stopped after the first write")
        try files.removeItem(at: a)
        let restarted = FylSyncModel(demo: false)
        let ambiguous = try await preview(restarted)
        try check(ambiguous.interrupted && ambiguous.changes.first?.action == .conflict,
                  "post-interruption edit becomes a conflict across relaunch")
        try check(ambiguous.interruptionNotice?.contains("recovery") == true, "recovery warning")
        restarted.sheet = .confirm
        restarted.apply(ReviewConsent(reviewedReplacements: true))
        try check(!restarted.busy && restarted.sheet == .confirm && !files.fileExists(atPath: a.path),
                  "replacements consent alone cannot approve interrupted operation")
        restarted.resolutions[filename] = .keepLocal
        restarted.apply(ReviewConsent(reviewedRecovery: true))
        try check(!restarted.busy && restarted.sheet == .confirm && files.fileExists(atPath: b.path),
                  "recovery consent alone cannot approve deletion")
        restarted.sheet = nil

        // Reconcile by hand to exercise the no-op, save-only review path.
        try put(a, "after review")
        let converged = try await preview(restarted)
        try check(converged.interrupted && converged.initial && converged.changes.isEmpty && restarted.canApply,
                  "matching folders after interruption can save a fresh comparison")
        restarted.sheet = .confirm
        restarted.apply()
        try check(!restarted.busy && restarted.sheet == .confirm && restarted.plan?.interrupted == true,
                  "saving requires explicit recovery confirmation")
        restarted.apply(ReviewConsent(reviewedRecovery: true))
        try await settle(restarted)
        try check(restarted.completed?.title == "Comparison saved", "acknowledged save succeeds")
        let clean = try await preview(restarted)
        try check(!clean.interrupted && clean.interruptionNotice == nil && !restarted.canApply,
                  "verified comparison clears the warning")

        var renamed = job
        renamed.name = "Renamed"
        restarted.addOrRename(renamed)
        let second = FylSyncModel(demo: false)
        try check(second.job == renamed && second.records.count == restarted.records.count, "pair and history restored")
        try check(second.records[2].vault == restarted.records[2].vault, "recovery location restored")
        second.remove()
        try check(second.jobs.isEmpty && files.fileExists(atPath:recovery.path) && files.fileExists(atPath:a.path),
                  "removal preserves originals and recovery")
        try await testDriveUI(second, library: library)
        try await testSelectionAndSettings(parent)
        try await testVaultControls(parent)
        try await testFileUse(parent)
        try await testBulkConflicts(parent)
        try put(library,"invalid JSON")
        let broken = FylSyncModel(demo: false)
        broken.addOrRename(job)
        try check(try !broken.idle && broken.storeError != nil && read(library) == "invalid JSON", "invalid library preserved")
        print("FylSync UI controller: \(checks) checks passed")
    }
}
#endif
