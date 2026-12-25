// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Requires disposable storage")
#endif
import Foundation
import Darwin

@main struct CompatibilityTests {
    static func main() {
        do { try run() } catch { print("FAILED: \(error.localizedDescription)"); exit(1) }
    }
    static func run() throws {
        let fm = FileManager.default
        let home = SyncService.home
        let temp = home.deletingLastPathComponent()
        precondition(temp.lastPathComponent.hasPrefix("FylSync-compat-"))
        let left = temp.appendingPathComponent("Source"), right = temp.appendingPathComponent("Backup")
        let silent: Report = {_,_,_ in}
        let live: Cancelled = {false}
        var pair = Job(name:"Existing projects", local:left.path, remote:right.path, isDrive:false,
                       settings:SyncSettings(vaultMode:.full))
        func check(_ condition: @autoclosure () throws -> Bool, _ message:String) throws {
            guard try condition() else { throw FylSyncError(message) }
        }
        func reject<T>(_ message:String, _ block:() throws -> T) throws {
            do { _ = try block() } catch { return }
            throw FylSyncError("Expected refusal: " + message)
        }
        func put(_ side:URL, _ path:String, _ value:String) throws {
            let url = side.appendingPathComponent(path)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(value.utf8).write(to:url, options:.atomic)
        }
        func read(_ side:URL, _ path:String) throws -> String {
            try String(contentsOf: side.appendingPathComponent(path),encoding:.utf8)
        }
        func scan() throws -> CompatibilityReport { try SyncService.compatibility(pair, progress:silent, cancelled:live) }
        func preview() throws -> Plan { try SyncService.compare(pair, progress:silent, cancelled:live) }
        func sync(_ plan:Plan) throws { _ = try SyncService.apply(plan,resolutions:[:],progress:silent,cancelled:live) }
        let path = "_BACKUP/Documents : Pro Tools/Take : A\\B 👩‍🎤.ptx"
        let long = String(repeating:"界", count:90) + ".txt"
        try put(left,path,"session")
        try put(left,long,"long")
        try put(left,"Link/old","initial")
        try put(left,"Private/old","private")
        try put(right,"Other","ok")
        try check(finderPath(path) == "_BACKUP/Documents / Pro Tools/Take / A\\B 👩‍🎤.ptx","Finder presentation")
        try validatePath(String(repeating: "界", count: 255))
        try validatePath(String(repeating: "a/", count: 127) + "file")
        try reject("depth") { try validatePath(String(repeating:"a/",count:128) + "file") }
        try reject("surrogate pairs") { try validatePath(String(repeating:"🎚",count:128)) }
        try reject("total bytes") { try validatePath(Array(repeating:String(repeating:"界",count:200),count:5).joined(separator:"/")) }
        for bad in ["\u{202E}hidden", "abc\u{2067}txt", "   ", "a/\u{301}b", "a/../b"] {
            try reject("unsafe path") { try validatePath(bad) }
        }
        let first = try scan()
        try check(first.metadataOnly && first.leftCount == 4 && first.rightCount == 1 && first.issues.isEmpty,"clean report")
        try reject("cancellation") { try SyncService.compatibility(pair,progress:silent,cancelled:{true}) }
        try check(!fm.fileExists(atPath:home.path) && !fm.fileExists(atPath:right.appendingPathComponent(path).path),"no state, lock, vault or file created")
        var draft = FilterDraft(pair.settings)
        try draft.add([left.appendingPathComponent(path)], in:left, match:.path, to:.exclude)
        var settings = pair.settings
        draft.apply(to:&settings)
        let matcher = Exclusions(settings)
        try check(matcher.excludes(path,false) && !matcher.excludes(path.replacingOccurrences(of:"\\",with:""),false),"literal filter")
        try sync(preview())
        try check(try read(right,path) == "session" && read(right,long) == "long","colon, backslash, ZWJ and long UTF-8 name")
        try put(right,path,"session edit")
        try sync(preview())
        try check(try read(left,path) == "session edit","reverse edit")
        let catalog = try SyncService.vaultContents(pair,progress:silent,cancelled:live)
        let item = catalog.items.first { $0.path == path && !$0.remote }!
        let restored = try SyncService.restore(SyncService.reviewRestore(item,for:pair,cancelled:live),progress:silent,cancelled:live)
        try check(try String(contentsOf:restored,encoding:.utf8) == "session","literal vault restore")
        try fm.removeItem(at:restored)
        let history = home.appendingPathComponent(pair.id.uuidString + ".state.json")
        let baseline = try Data(contentsOf:history)
        print("PASS – metadata only, no writes, cancel, Finder slash, backslash, long Unicode, emoji, filters, bidirectional edits and restore")

        let link = left.appendingPathComponent("Link")
        let held = temp.appendingPathComponent("Held")
        try fm.moveItem(at:link,to:held)
        try fm.createSymbolicLink(at:link,withDestinationURL:temp)
        let locked = left.appendingPathComponent("Private")
        try fm.setAttributes([.posixPermissions:0],ofItemAtPath:locked.path)
        defer { try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:locked.path) }
        try put(right,"Link/old","partner edit")
        try put(left,"Links/ok","safe")
        try put(left,"bad\nname","line")
        try put(left,"FileFolder","file")
        try put(right,"FileFolder/child","child")
        try put(left,"Space /a","a")
        try put(right,"Space/b","b")
        try put(left,"Fork","fork data")
        let fork = left.appendingPathComponent("Fork").path
        try check(setxattr(fork,"com.apple.ResourceFork","abc",3,0,0) == 0,"resource fork fixture")
        try put(right,"Fork","ordinary")
        try put(left,"Hard","hard")
        try fm.linkItem(at:left.appendingPathComponent("Hard"),to:left.appendingPathComponent("Hard2"))
        try check(mkfifo(left.appendingPathComponent("Pipe").path,0o600) == 0,"FIFO fixture")
        let report = try scan()
        let paths = Set(report.issues.map(\.path))
        try check(paths.isSuperset(of:["Link","Private","FileFolder","Space ","Space","Hard","Hard2","Pipe","Fork","bad\nname"]), "missing protected path: \(paths)")
        try check(report.issues.contains { $0.reason.contains("U+000A") && $0.displayPath == "bad‹U+000A›name" }, "specific offending character")
        try check(try Data(contentsOf:history) == baseline, "scan leaves previous history untouched")
        pair.settings.inclusions = ["old","child"]
        let filtered = try preview()
        try check(filtered.changes.isEmpty && Set(filtered.issues.map(\.path)).isSuperset(of:["Link","FileFolder"]),
                  "include filters cannot hide a blocking link or file")
        pair.settings.inclusions = nil
        for mode in [SyncMode.twoWay, .mirror, .update, .custom] {
            pair.settings.mode = mode
            let plan = try preview()
            try check(plan.changes.map(\.path) == ["Links/ok"] && plan.issues == report.issues,"isolation in \(mode)")
        }
        pair.settings.mode = .twoWay
        let stale = try preview()
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:locked.path)
        try reject("unblocked after review") { try sync(stale) }
        try fm.setAttributes([.posixPermissions:0],ofItemAtPath:locked.path)
        try sync(preview())
        try check(try read(right,"Links/ok") == "safe" && read(right,"Private/old") == "private" &&
                read(right,"Fork") == "ordinary" && read(right,"Link/old") == "partner edit","protected both sides")
        try fm.removeItem(at:link)
        try fm.moveItem(at:held,to:link)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:locked.path)
        try fm.removeItem(at:locked.appendingPathComponent("old"))
        let after = try preview()
        try check(after.changes.first { $0.path == "Link/old" }?.action == .download &&
                  after.changes.first { $0.path == "Private/old" }?.action == .deleteRemote,"history preserved across skips")
        let conflict = "Another.txt"
        try put(left,conflict,"ours")
        try put(right,conflict,"theirs")
        let unreviewed = try preview()
        let hash = sha256(Data("theirs".utf8)).prefix(8)
        let sibling = left.appendingPathComponent("Another (Remote \(hash)).txt")
        try fm.createSymbolicLink(at:sibling,withDestinationURL:temp)
        try reject("new issue after preview") { try sync(unreviewed) }
        let reviewed = try preview()
        try check(reviewed.changes.first(where: { $0.path == conflict })?.action == .conflict, "unrelated conflict is reviewable")
        try reject("Keep both cannot overwrite a skipped sibling") { try sync(reviewed) }
        try check(try read(left,conflict) == "ours" && read(right,conflict) == "theirs" &&
                  fm.destinationOfSymbolicLink(atPath:sibling.path) == temp.path,"both versions and blocked sibling preserved")
        try put(left,".fylsync-tmp-unresolved","stop")
        try reject("unfinished transfer") { try scan() }
        try reject("unfinished compare") { try preview() }
        try fm.removeItem(at:left.appendingPathComponent(".fylsync-tmp-unresolved"))
        try Data("broken".utf8).write(to:history)
        try reject("corrupt history") { try scan() }
        try reject("corrupt comparison") { try preview() }
        print("PASS – permission loss, links, FIFO, resource forks, control characters, collisions, all four modes, stale reviews, protected history and blocking errors")
    }
}
