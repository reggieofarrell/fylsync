// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Requires isolated test storage")
#endif
import Foundation

@main @MainActor struct DriveRoots {
    static func main() async {
        do { try await run() } catch { print(error.localizedDescription); exit(1) }
    }

    static func run() async throws {
        let fm = FileManager.default
        let temp = SyncService.home.deletingLastPathComponent()
        precondition(temp.lastPathComponent.hasPrefix("FylSync-roots-"))
        let name = "FylSync Test " + UUID().uuidString
        let root = URL(fileURLWithPath: "/Volumes/" + name, isDirectory: true)
        precondition(!fm.fileExists(atPath: root.path))
        let partner = temp.appendingPathComponent("Backup")
        try fm.createDirectory(at: partner, withIntermediateDirectories: false)
        let original = temp.appendingPathComponent("original.sparseimage").path
        let replacement = temp.appendingPathComponent("second.sparseimage").path
        func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw FylSyncError("Drive root test failed: " + message) }
        }
        func reject<T>(_ text: String, _ action: () throws -> T) throws {
            do { _ = try action() } catch where error.localizedDescription.localizedCaseInsensitiveContains(text) { return }
            throw FylSyncError("Expected refusal: " + text)
        }
        func image(_ args: String...) throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            task.arguments = args + ["-quiet"]
            try task.run()
            task.waitUntilExit()
            try require(task.terminationStatus == 0, "hdiutil \(args[0])")
        }
        var mounted = false
        func attach(_ path: String, readOnly: Bool = false) throws {
            try require(!fm.fileExists(atPath:root.path), "unoccupied mount point")
            try image("attach", "-noautoopen", "-nobrowse", readOnly ? "-readonly" : "-readwrite", path)
            try require(fm.fileExists(atPath:root.path), "mounted test image")
            mounted = true
        }
        func detach() throws {
            try image("detach", root.path)
            mounted = false
        }
        defer { if mounted { try? detach() } }
        try image("create", "-size", "128m", "-fs", "HFS+J", "-volname", name, "-type", "SPARSE", original)
        try image("create", "-size", "160m", "-fs", "APFS", "-volname", name, "-type", "SPARSE", replacement)
        let pair = Job(name:"Existing", local:root.path, remote:partner.path, isDrive:false, settings:SyncSettings(vaultMode:.full))
        let quiet: Report = {_,_,_ in}
        let live: Cancelled = {false}
        func compare(_ job: Job) throws -> Plan { try SyncService.compare(job, progress:quiet, cancelled:live) }
        @discardableResult func apply(_ plan: Plan) throws -> URL {
            try SyncService.apply(plan, resolutions:[:], progress:quiet, cancelled:live)
        }
        func settle(_ model: FylSyncModel) async throws {
            for _ in 0..<1000 where model.busy { try await Task.sleep(nanoseconds:10_000_000) }
            try require(!model.busy && model.plan != nil, model.error ?? "compare timed out")
        }
        for path in ["/", "/System/Volumes/Data"] {
            try reject("startup") { try Disk(path, allowVolume:true, cancelled:live) }
        }
        try reject("disconnected") { try VolumeReview(pair) }
        try attach(original)
        try reject("confirmed") { try SyncService.location(root) }
        try reject("confirm") { try compare(pair) }
        let item = root.appendingPathComponent("Session.txt")
        let copy = partner.appendingPathComponent("Session.txt")
        let initial = Data("first".utf8)
        try initial.write(to:item)
        try fm.createDirectory(at:root.appendingPathComponent("_gsdata_"),withIntermediateDirectories:true)
        try initial.write(to:root.appendingPathComponent("_gsdata_/private"))
        try initial.write(to:root.appendingPathComponent(".AppleDB"))
        let nested = root.appendingPathComponent("Child")
        try fm.createDirectory(at:nested, withIntermediateDirectories:false)
        var overlap = pair
        overlap.remote = nested.path
        try reject("separate") { try VolumeReview(overlap) }
        let link = temp.appendingPathComponent("Alias")
        try fm.createSymbolicLink(at:link, withDestinationURL:root)
        try reject("symbolic") { try Disk(link.path, allowVolume:true, cancelled:live) }
        let report = try SyncService.compatibility(pair,progress:quiet,cancelled:live)
        try require(report.issues.isEmpty && report.leftCount == 1 && report.rightCount == 0, "legacy pair scan")
        try reject("confirm") { try compare(pair) }
        let model = FylSyncModel()
        model.addOrRename(pair)
        model.compare()
        try require(model.sheet == .volume && model.volumeReview != nil && !model.busy && model.plan == nil, "existing pair asks before scanning")
        model.sheet = nil
        model.confirmVolume()
        try require(model.job == pair && model.plan == nil && model.volumeReview == nil, "cancel leaves no approval")
        model.compare()
        model.confirmVolume()
        try await settle(model)
        let approved = model.job!
        let preview = model.plan!
        try require(approved.volumePins?.count == 2 && preview.changes.map(\.path) == ["Session.txt"], "confirmed pair and metadata exclusions")
        try require(!fm.fileExists(atPath:copy.path), "confirmation does not apply")
        let relaunched = FylSyncModel()
        try require(relaunched.job == approved, "saved identities")
        relaunched.compare()
        try await settle(relaunched)
        try require(relaunched.sheet == nil, "no repeat warning")
        let moved = temp.appendingPathComponent("OriginalBackup")
        try fm.moveItem(at:partner, to:moved)
        try fm.createDirectory(at:partner, withIntermediateDirectories:false)
        try reject("changed") { try apply(preview) }
        try fm.removeItem(at:partner)
        try fm.moveItem(at:moved, to:partner)
        let review = try VolumeReview(pair)
        try detach()
        try reject("disconnected") { try compare(approved) }
        try reject("disconnected") { try apply(preview) }
        try attach(replacement)
        try reject("changed") { try review.confirmed() }
        try reject("changed") { try compare(approved) }
        try reject("changed") { try apply(preview) }
        try reject("changed") { try FilterDraft.root(for:approved, right:false) }
        try require(!fm.fileExists(atPath:copy.path) && !fm.fileExists(atPath:item.path), "no writes to substituted drive")
        print("PASS – confirmation, cancellation, relaunch, startup disk, overlap, missing drive and same-name replacement before first sync")
        var reversed = Job(name:"Right drive",local:partner.path,remote:root.path,isDrive:false)
        reversed = try VolumeReview(reversed).confirmed()
        try initial.write(to:copy)
        try apply(compare(reversed))
        try require(try Data(contentsOf:item) == initial, "APFS as right endpoint")
        try fm.removeItem(at:copy)
        try detach()
        try attach(original, readOnly:true)
        try reject("read-only") { try compare(approved) }
        try detach()
        try attach(original)
        try apply(compare(approved))
        try require(try Data(contentsOf:copy) == initial, "HFS+ original remounted")
        let edited = Data("new".utf8)
        try edited.write(to:copy)
        try apply(compare(approved))
        try require(try Data(contentsOf:item) == edited, "edit returned to volume")
        let catalog = try SyncService.vaultContents(approved,progress:quiet,cancelled:live)
        let entry = catalog.items.first { !$0.remote && $0.path == "Session.txt" }!
        let restore = try SyncService.reviewRestore(entry, for:approved,cancelled:live)
        try detach()
        try attach(replacement)
        try reject("changed") { try SyncService.restore(restore,progress:quiet,cancelled:live) }
        try detach()
        try attach(original)
        let restored = try SyncService.restore(restore,progress:quiet,cancelled:live)
        try require(try Data(contentsOf:restored) == initial, "vault restored on original volume")
        let sessionPath = "_BACKUP/Documents : Pro Tools/Mix : 01.ptx"
        let project = root.appendingPathComponent(sessionPath)
        let backup = partner.appendingPathComponent(sessionPath)
        try fm.createDirectory(at:project.deletingLastPathComponent(),withIntermediateDirectories:true)
        try initial.write(to:project)
        let scan = try SyncService.compatibility(approved,progress:quiet,cancelled:live)
        try require(scan.issues.isEmpty && !fm.fileExists(atPath:backup.path), "HFS+ read-only scan")
        try apply(compare(approved))
        try require(try Data(contentsOf:backup) == initial, "HFS+ Finder slash copy")
        try edited.write(to:backup)
        try apply(compare(approved))
        try require(try Data(contentsOf:project) == edited, "HFS+ Finder slash reverse edit")
        print("PASS – whole-drive scan without approval changes and HFS+ Finder slash round trip")
        // Force a failure in the HFS+ gap, first with an empty slot, then with
        // another writer filling it. The previous version must survive both.
        do {
            let disk = try approved.openDisk(root.path, cancelled:live)
            let source = try StagedFile(restored, stamp:entry.stamp, cancelled:live)
            let target = "Session.txt"
            let originalStamp = try disk.scan()[target]!
            disk.afterSetAside = { throw FylSyncError("Injected interruption") }
            try reject("Injected interruption") {
                try disk.install(source, to:target, expected:originalStamp, cache:temp, recheck:{})
            }
            try require(try Data(contentsOf:item) == edited, "restore original when exclusive publish fails")
            let restoredStamp = try disk.scan()[target]!
            let competing = Data("another writer".utf8)
            disk.afterSetAside = { try competing.write(to:item,options:.withoutOverwriting) }
            try reject("Couldn’t replace") {
                try disk.install(source, to:target, expected:restoredStamp, cache:temp, recheck:{})
            }
            let remains = try fm.contentsOfDirectory(atPath:root.path).filter { $0.hasPrefix(".fylsync-tmp-") }
            try require(try remains.count == 1 && Data(contentsOf:root.appendingPathComponent(remains[0])) == edited &&
                        Data(contentsOf:item) == competing, "keep both original and competing content")
            try reject("Unfinished transfer") { try disk.scan() }
            print("PASS – HFS+ rollback and competing writer preserved, unfinished transfer stops the next scan")
        }
        var cloud = Job(name:"Cloud",local:root.path,remote:"folder-id",isDrive:true)
        cloud = try VolumeReview(cloud).confirmed()
        try require(cloud.volumePins?.count == 1 && cloud.wholeDrives == [root.path], "Drive IDs are never opened as disks")
        try detach()
        print("PASS – read-only refusal, APFS right side, HFS+ left side, two-way sync, remount, vault restore and Drive pair selection")
    }
}
