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
        let job = Job(id:UUID(uuidString:"901CE32E-1287-4C49-AE69-34EBACAEB7AA")!, name:"External",local:left.path,remote:right.path,isDrive:false)
        let noop: Report = {_,_,_ in}
        let plan = { try SyncService.compare(job,progress:noop,cancelled:{false}) }
        func apply() throws -> URL { try SyncService.apply(plan(),resolutions:[:],progress:noop,cancelled:{false}) }
        func require(_ result: @autoclosure () throws -> Bool, _ reason: String) throws {
            guard try result() else { throw FylSyncError("Volume test failed: " + reason) }
        }
        var a = stat(), b = stat()
        try require(stat(mount.path,&a) == 0 && stat(parent.path,&b) == 0,"volume setup")
        if CommandLine.arguments.last == "absent" {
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
            try first.write(to:x)
            let run = try apply()
            try require(try Data(contentsOf:y) == first && Data(contentsOf:run.appendingPathComponent("Local/" + title)) == first,"capture across devices")
            try second.write(to:y)
            let run2 = try apply()
            try require(try Data(contentsOf:x) == second && Data(contentsOf:run2.appendingPathComponent("Local/" + title)) == first,"replace across devices")
            print("PASS – separate APFS volume transfers and original recovery in both directions")
        } else {
            try require(try plan().changes.isEmpty, "agreement after remount")
            try fm.removeItem(at:y)
            let run3 = try apply()
            try require(try Data(contentsOf:run3.appendingPathComponent("Local/" + title)) == second && !fm.fileExists(atPath:x.path),"removal after remount")
            print("PASS – remounted volume identity and recoverable removal")
        }
    }
}
