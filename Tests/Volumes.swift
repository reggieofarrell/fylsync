#if !FYLSYNC_TESTS
#error("Use Scripts/test-volumes.sh")
#endif
import Foundation
import Darwin

@main enum VolumeTests {
    static func main() throws {
        let parent = SyncService.home.deletingLastPathComponent()
        precondition(parent.lastPathComponent.hasPrefix("FylSync-volume-"))
        let mount = parent.appendingPathComponent("Volume")
        let left = mount.appendingPathComponent("Project")
        let right = parent.appendingPathComponent("Partner")
        let fm = FileManager.default
        let job = Job(id:UUID(uuidString:"901CE32E-1287-4C49-AE69-34EBACAEB7AA")!, name:"External",local:left.path,remote:right.path,isDrive:false,settings:SyncSettings(vaultMode:.full))
        let noop: Report = {_,_,_ in}
        let plan = { try SyncService.compare(job,progress:noop,cancelled:{false}) }
        func apply() throws -> URL { try SyncService.apply(plan(),resolutions:[:],progress:noop,cancelled:{false}) }
        func require(_ result: @autoclosure () throws -> Bool, _ reason: String) throws {
            guard try result() else { throw FylSyncError("Volume test failed: " + reason) }
        }
        var a = stat(), b = stat()
        try require(stat(mount.path,&a) == 0 && stat(parent.path,&b) == 0,"volume setup")
        let archive = mount.appendingPathComponent("Archive")
        let saved = parent.appendingPathComponent("external-job.json")
        let source = parent.appendingPathComponent("Source")
        let dest = parent.appendingPathComponent("Destination")
        let doc = source.appendingPathComponent("test.bin")
        func load() throws -> Job { try JSONDecoder().decode(Job.self, from: Data(contentsOf: saved)) }
        func sync(_ pair: Job) throws -> URL {
            let preview = try SyncService.compare(pair, progress: noop, cancelled: { false })
            return try SyncService.apply(preview, resolutions: [:], progress: noop, cancelled: { false })
        }
        if CommandLine.arguments.last == "absent" {
            let pair = try load()
            var rejected = false
            do { _ = try SyncService.compare(pair, progress: noop, cancelled: { false }) } catch { rejected = true }
            try require(rejected && !fm.fileExists(atPath: archive.path), "missing custom vault blocked without recreating folder")
            try require(a.st_dev == b.st_dev,"detachment")
            do { _ = try plan() } catch { print("PASS – detached volume rejected before comparison"); return }
            throw FylSyncError("A detached volume did not block sync")
        }
        try require(a.st_dev != b.st_dev,"separate filesystem")
        let title = "Project.als"
        let x = left.appendingPathComponent(title), y = right.appendingPathComponent(title)
        let first = Data(repeating:0x8a,count:1048577), second = Data("new bytes".utf8)
        if CommandLine.arguments.last == "mount" {
            for directory in [left,right] { try fm.createDirectory(at:directory,withIntermediateDirectories:false) }
            for dir in [source, dest, archive] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
            var pair = Job(name: "Archive", local: source.path, remote: dest.path, isDrive: false)
            pair.settings.vaultLocation = try SyncService.location(archive)
            pair.settings.keepRuns = 1
            try JSONEncoder().encode(pair).write(to: saved)
            try first.write(to: doc)
            try require(try !fm.fileExists(atPath: sync(pair).path), "discard successful creation on external disk")
            try second.write(to: doc)
            let prior = try sync(pair)
            try require(try Data(contentsOf: prior.appendingPathComponent("Remote/test.bin")) == first, "external protection")
            try first.write(to:x)
            let run = try apply()
            try require(try Data(contentsOf:y) == first && Data(contentsOf:run.appendingPathComponent("Local/" + title)) == first,"capture across devices")
            try second.write(to:y)
            let run2 = try apply()
            try require(try Data(contentsOf:x) == second && Data(contentsOf:run2.appendingPathComponent("Local/" + title)) == first,"replace across devices")
            print("PASS – separate APFS volume transfers and original recovery in both directions")
        } else {
            let pair = try load()
            func contents() throws -> VaultCatalog {
                try SyncService.vaultContents(pair, progress: noop, cancelled: { false })
            }
            try require(try contents().items.count == 1, "remounted custom vault")
            let restore = try SyncService.reviewRestore(contents().items[0], for: pair, cancelled: { false })
            let copy = try SyncService.restore(restore, progress: noop, cancelled: { false })
            try require(try Data(contentsOf: copy) == first, "restore across volumes")
            try first.write(to: doc)
            let latest = try sync(pair)
            try require(try contents().runs == [latest.lastPathComponent], "external retention")
            try SyncService.clearVault(pair, runs: contents().runs, cancelled: { false })
            try require(try contents().items.isEmpty && Data(contentsOf: doc) == first, "external clear")
            print("PASS – external vault disconnect, remount, restore, pruning and clear")
            try require(try plan().changes.isEmpty, "agreement after remount")
            try fm.removeItem(at:y)
            let run3 = try apply()
            try require(try Data(contentsOf:run3.appendingPathComponent("Local/" + title)) == second && !fm.fileExists(atPath:x.path),"removal after remount")
            print("PASS – remounted volume identity and recoverable removal")
        }
    }
}
