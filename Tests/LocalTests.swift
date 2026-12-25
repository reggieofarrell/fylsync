import Foundation
import Darwin

private let files = FileManager.default
private var passes = 0
private func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
    guard try value() else { throw FylSyncError("FAILED: " + label) }
    passes += 1
}
private func reject(_ title: String, _ block: () throws -> Void) throws {
    do { try block() } catch { passes += 1; return }
    throw FylSyncError("FAILED: Expected refusal: " + title)
}
private func put(_ root: URL, _ path: String, _ text: String) throws {
    let url = root.appendingPathComponent(path)
    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
}
private func read(_ root: URL, _ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}
private func exists(_ root: URL,_ path: String) -> Bool { files.fileExists(atPath: root.appendingPathComponent(path).path) }
private let none: Report = { _,_,_ in }
private func compare(_ job: Job) throws -> Plan { try SyncService.compare(job, progress: none, cancelled: { false }) }
@discardableResult private func apply(_ plan: Plan, _ choices: [String:Resolution] = [:]) throws -> URL {
    try SyncService.apply(plan, resolutions: choices, progress: none, cancelled: { false })
}
private func folder(_ url: URL) throws -> URL {
    try files.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
@main struct LocalTests {
    static func main() throws {
        let parent = SyncService.home.deletingLastPathComponent()
        precondition(parent.lastPathComponent.hasPrefix("FylSync-testing-"))
        let local = try folder(parent.appendingPathComponent("Master"))
        let remote = try folder(parent.appendingPathComponent("Shared"))
        let third = try folder(parent.appendingPathComponent("Partner"))
        let job = Job(name: "Song", local: local.path, remote: remote.path, isDrive: false, settings: SyncSettings(vaultMode: .full))
        let partner = Job(name: "Song", local: third.path, remote: remote.path, isDrive: false)
        let empty = try compare(job)
        try check(empty.changes.isEmpty && empty.initial, "empty pair")
        try check(!exists(local, "sync.ffs_db"), "read-only comparison")
        try put(local,"Track/Live.als","alpha")
        try put(local,"Track/Samples/🎧.wav","0123456789")
        try put(local,"Track/Samples/e\u{301}.wav","accent")
        try put(local,"Track/empty","")
        try put(local,"Track/.DS_Store","ignored")
        try put(local,"_gsdata_/private","ignored")
        try put(local,"sync.ffs_db","ignored")
        try put(local,".visible-hidden","file")
        let p = try compare(job)
        try check(p.changes.count == 5 && p.changes.allSatisfy { $0.action == .upload }, "preview creates")
        try check(!exists(remote,"Track"), "compare did not mutate")
        let vault = try apply(p)
        try check(try read(vault,"Local/Track/Live.als") == "alpha","origin preserved")
        try check(try read(remote,"Track/Samples/é.wav") == "accent","Unicode filename")
        try check(!exists(remote,"_gsdata_") && !exists(remote,"sync.ffs_db") && !exists(remote,"Track/.DS_Store"),"internal exclusions")
        try reject("stale preview replay") { try apply(p) }
        try check(try compare(job).changes.isEmpty, "stable baseline")
        let download = try compare(partner)
        try check(download.changes.count == 5 && download.changes.allSatisfy { $0.action == .download }, "cold partner")
        try apply(download)
        try put(third,"Track/New Set.als","beta")
        try apply(compare(partner))
        try apply(compare(job))
        try check(try read(local, "Track/New Set.als") == "beta", "two independent clients")
        let oldTime = try files.attributesOfItem(atPath: local.appendingPathComponent("Track/Live.als").path)[.modificationDate]!
        try put(local,"Track/Live.als","bravo")
        try files.setAttributes([.modificationDate:oldTime], ofItemAtPath:local.appendingPathComponent("Track/Live.als").path)
        let overwrite = try compare(job)
        try check(overwrite.changes.count == 1 && overwrite.changes[0].action == .upload, "same timestamp, same size, new bytes")
        let old = try apply(overwrite)
        try check(try read(old, "Remote/Track/Live.als") == "alpha", "overwritten bytes recoverable")
        try put(local,"Track/Live.als","left")
        try put(remote,"Track/Live.als","right")
        let c = try compare(job)
        try check(c.changes.count == 1 && c.changes.first?.action == .conflict, "both modified")
        try apply(c)
        let siblings = try files.contentsOfDirectory(atPath:local.appendingPathComponent("Track").path).filter { $0.hasPrefix("Live (Remote ") }
        try check(siblings.count == 1, "conflict creates sibling")
        for root in [local, remote] {
            try check(try read(root,"Track/" + siblings[0]) == "right" && read(root,"Track/Live.als") == "left", "both files preserved")
        }
        try files.removeItem(at:local.appendingPathComponent("Track/Live.als"))
        try put(remote,"Track/Live.als","rescue")
        let editDelete = try compare(job)
        try check(editDelete.changes.first?.action == .conflict, "delete versus change")
        try apply(editDelete)
        try check(try read(local,"Track/Live.als") == "rescue", "keep both preserves edited survivor")
        try files.removeItem(at: remote.appendingPathComponent("Track/Live.als"))
        let deletion = try compare(job)
        try check(deletion.changes.first?.action == .deleteLocal, "confirmed remote delete")
        let recover = try apply(deletion)
        try check(try read(recover,"Local/Track/Live.als") == "rescue" && !exists(local,"Track/Live.als"), "recoverable deletion")
        try put(local,"Track/New Set.als","mine")
        try put(remote,"Track/New Set.als","theirs")
        try apply(compare(job),["Track/New Set.als":.keepRemote])
        try check(try read(local,"Track/New Set.als") == "theirs","keep remote")
        try put(local,"Track/New Set.als","local again")
        try put(remote,"Track/New Set.als","remote again")
        try apply(compare(job),["Track/New Set.als":.keepLocal])
        try check(try read(remote,"Track/New Set.als") == "local again","keep local")
        try put(local,"Track/New Set.als","changed")
        let stale = try compare(job)
        try put(remote,"Track/New Set.als","newer")
        try reject("reviewed target changed") { try apply(stale) }
        try check(try read(remote,"Track/New Set.als") == "newer","changes after compare survive")
        try reject("reviewed action altered") {
            let current = try compare(job)
            let forged = Plan(job: job, changes: [], local: current.local, remote: current.remote, token: current.token, initial: current.initial)
            try apply(forged)
        }
        try apply(compare(job),["Track/New Set.als":.keepRemote])
        try put(local, "dynamic","1")
        let fresh = try compare(job)
        var injected = false
        try reject("race after staging") {
            _ = try SyncService.apply(fresh, resolutions: [:], progress: { status,_,_ in
                if status.hasPrefix("Applying") && !injected {
                    injected = true; try! put(remote, "dynamic","racing")
                }
            },cancelled: { false })
        }
        try check(try injected && read(remote,"dynamic") == "racing","exclusive create")
        try apply(compare(job), ["dynamic":.keepLocal])
        try put(local, "dynamic","replacement")
        injected = false
        try reject("overwrite changed target after last compare") {
            _ = try SyncService.apply(compare(job), resolutions: [:], progress: { status,_,_ in
                if status.hasPrefix("Applying") && !injected {
                    injected = true; try! put(remote, "dynamic","changed again")
                }
            },cancelled: { false })
        }
        try check(try read(remote,"dynamic") == "changed again", "raced overwrite refused")
        try apply(compare(job))
        try put(local,"one","a")
        try put(local,"two","b")
        let interrupted = try compare(job)
        var cancel = false
        try reject("cancellation after one operation") {
            _ = try SyncService.apply(interrupted, resolutions: [:], progress: { status,index,_ in
                if status.hasPrefix("Applying") && index == 1 { cancel = true }
            },cancelled: { cancel })
        }
        try check(exists(remote, "one") && !exists(remote,"two"), "partial application explicit")
        try apply(compare(job))
        try check(try read(remote,"two") == "b","resume by comparison")
        try reject("overlapping roots") { _ = try compare(Job(name:"bad",local:local.path,remote:local.appendingPathComponent("Track").path,isDrive:false)) }
        try reject("same root") { _ = try compare(Job(name:"bad",local:remote.path,remote:remote.path,isDrive:false)) }
        let link = local.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: third)
        try check(try compare(job).issues.contains { $0.path == "link" }, "directory symlink isolated")
        try files.removeItem(at: link)
        try files.linkItem(at: local.appendingPathComponent("one"), to:link)
        try check(try compare(job).issues.contains { $0.path == "link" }, "hardlink isolated")
        try files.removeItem(at: link)
        try check(mkfifo(link.path, 0o600) == 0,"fifo fixture")
        try check(try compare(job).issues.contains { $0.path == "link" }, "FIFO isolated")
        try files.removeItem(at:link)
        try put(local,"BIG","")
        try check(truncate(local.appendingPathComponent("BIG").path,536870913) == 0,"sparse fixture")
        try check(try compare(job).local["BIG"]?.size == 536870913, "scan beyond old cap")
        try files.removeItem(at: local.appendingPathComponent("BIG"))
        try put(local,"Case.wav","left")
        try put(remote,"case.wav","right")
        let collision = try compare(job)
        try check(Set(collision.issues.map(\.path)) == ["Case.wav","case.wav"] && collision.changes.isEmpty, "cross-root case collision protected")
        try files.removeItem(at: local.appendingPathComponent("Case.wav"))
        try files.removeItem(at: remote.appendingPathComponent("case.wav"))
        for item in ["../x","../\u{301}x","x/\u{301}z","a/../x","/absolute","b//x","b/./z","a\nb","a\0b","a/.DS_Store"] {
            try reject("path traversal \(item)") { try validatePath(item) }
        }
        let fake = parent.appendingPathComponent("swapped")
        try files.moveItem(at:remote,to:fake)
        _ = try folder(remote)
        try reject("replaced folder identity") { _ = try compare(job) }
        try files.removeItem(at:remote); try files.moveItem(at:fake,to:remote)
        try put(local,".fylsync-tmp-abandoned","displaced")
        try reject("leftover transaction") { _ = try compare(job) }
        try check(try read(local,".fylsync-tmp-abandoned") == "displaced","abandoned staging bytes retained")
        try files.removeItem(at:local.appendingPathComponent(".fylsync-tmp-abandoned"))
        var lockRejected = false
        _ = try SyncService.compare(job,progress:{ _,_,_ in
            if !lockRejected {
                do { _ = try compare(job) } catch { lockRejected = error.localizedDescription.contains("Another FylSync") }
            }
        }, cancelled:{false})
        try check(lockRejected,"simultaneous second sync refused")
        let identityJob = Job(name:"reversed pair",local:job.remote,remote:job.local,isDrive:false)
        var swapped = identityJob
        swapped.id = job.id
        try reject("reversed comparison sides") { _ = try compare(swapped) }
        let vaultSource = remote.appendingPathComponent("dynamic")
        try check(setxattr(vaultSource.path,"org.fylsync.marker","saved",5,0,0) == 0,"recovery metadata fixture")
        try put(local,"dynamic","new local edit")
        let version = try apply(compare(job)).appendingPathComponent("Remote/dynamic")
        var buf = [UInt8](repeating:0,count:5)
        try check(getxattr(version.path,"org.fylsync.marker",&buf,5,0,0) == 5 && String(decoding:buf,as:UTF8.self) == "saved","local metadata recovered")
        let backup = SyncService.home.appendingPathComponent(job.id.uuidString + ".state.json")
        try put(SyncService.home,backup.lastPathComponent,"{}")
        try reject("corrupt history") { _ = try compare(job) }
        print("PASS – \(passes) local safety and collaboration assertions")
    }
}
