// GPL-3.0-only. A real process exits without Swift cleanup after the first update.
// All fixtures and state are children of the unique test runner's private folder.
#if !FYLSYNC_TESTS
#error("Compile only from Scripts/test-local.sh")
#endif
import Foundation
import Darwin

@main enum CrashCheck {
    static func main() throws {
        let fm = FileManager.default, home = SyncService.home
        let root = home.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("FylSync-testing-"), "Missing disposable test root")
        let a = root.appendingPathComponent("Crash A"), b = root.appendingPathComponent("Crash B")
        let job = Job(id: UUID(uuidString:"BA651116-B21E-4CA3-9FB7-D083D7F6129E")!,name:"Crash",local:a.path,remote:b.path,isDrive:false)
        let silent: Report = { _,_,_ in }
        func preview() throws -> Plan { try SyncService.compare(job,progress:silent,cancelled:{false}) }
        @discardableResult func apply(_ plan: Plan, _ cb: @escaping Report = {_,_,_ in}) throws -> URL {
            try SyncService.apply(plan,resolutions:[:],progress:cb,cancelled:{false})
        }
        func put(_ folder: URL,_ path: String,_ text: String) throws {
            try Data(text.utf8).write(to:folder.appendingPathComponent(path),options:.atomic)
        }
        func read(_ folder: URL,_ name: String) throws -> String {
            try String(contentsOf:folder.appendingPathComponent(name),encoding:.utf8)
        }
        func assertTrue(_ b: @autoclosure () throws -> Bool, _ reason: String) throws {
            guard try b() else { throw FylSyncError("Crash check failed: " + reason) }
        }
        func rejects(_ work: () throws -> Void) throws {
            do { try work() } catch { return }
            throw FylSyncError("Unexpected success in fault test.")
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--child"]) {
            try apply(preview()) { label,i,_ in
                if i == 1 && label.hasPrefix("Applying") { _exit(79) }
            }
            throw FylSyncError("Did not reach forced interruption")
        }
        for dir in [a,b] { try fm.createDirectory(at:dir,withIntermediateDirectories:false) }
        for path in ["one","two"] { try put(a,path,"before") }
        try apply(preview())
        let stateURL = home.appendingPathComponent(job.id.uuidString + ".state.json")
        let pendingURL = home.appendingPathComponent(job.id.uuidString + ".pending.json")
        let firstState = try Data(contentsOf:stateURL)
        for path in ["one","two"] { try put(a,path,"revision") }
        let stale = try preview()
        let child = Process()
        child.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
        child.arguments = ["--child"]
        try child.run()
        child.waitUntilExit()
        try assertTrue(child.terminationStatus == 79, "abrupt child termination")
        try assertTrue(try Data(contentsOf:stateURL) == firstState,"baseline must not advance")
        try assertTrue(try read(b,"one") == "revision" && read(b,"two") == "before","exactly one write completed")
        let stopped = try preview()
        try assertTrue(stopped.interrupted && stopped.changes.count == 1 && stopped.changes[0].path == "two", "restart rechecks both sides")
        // The partner intentionally reverted their file to the PREVIOUS baseline
        // after the first transfer. Never treat that as an ordinary overwrite.
        try put(b,"one","before")
        try rejects { _ = try apply(stale) }
        let next = try preview()
        try assertTrue(next.interrupted && next.changes.first?.action == .conflict,"revert detected as ambiguous")
        let marker = try Data(contentsOf:pendingURL)
        try Data("damaged".utf8).write(to:pendingURL)
        try rejects { _ = try preview() }
        try marker.write(to:pendingURL)
        let vault = try apply(next)
        try assertTrue(try read(vault,"Remote/one") == "before","pre-overwrite copy")
        let checked = try preview()
        try assertTrue(!checked.interrupted && checked.changes.isEmpty && !checked.initial, "resumed commit")
        try assertTrue(!fm.fileExists(atPath:pendingURL.path),"marker cleanup")
        for dir in [a,b] {
            let other = try fm.contentsOfDirectory(atPath:dir.path).first { $0.hasPrefix("one (Remote ") }
            try assertTrue(try other != nil && read(dir,other!) == "before" && read(dir,"one") == "revision","both versions retained")
        }
        // A creation has already reached the other side when the client loses
        // its confirmation. The next review can save an agreement without copying.
        try put(a,"three","fresh")
        var cancel = false
        try rejects {
            _ = try SyncService.apply(preview(),resolutions:[:],progress:{ label,_,_ in
                if label.hasPrefix("Verifying local") { cancel = true }
            },cancelled:{cancel})
        }
        let same = try preview()
        try assertTrue(same.interrupted && same.initial && same.changes.isEmpty,"ambiguous commit re-reviewed")
        try apply(same)
        try assertTrue(try !preview().interrupted, "save agreement clears marker")
        // Source is edited between staging and destination write.
        try put(a,"one","new revision")
        var injected = false
        try rejects {
            try apply(preview()) { label,_,_ in
                if label.hasPrefix("Applying") && !injected { injected = true; try! put(a,"one","newer revision") }
            }
        }
        try assertTrue(try injected && read(b,"one") == "revision","stale source refused")
        try apply(preview())
        // A file reappears during review of its removal.
        try fm.removeItem(at:a.appendingPathComponent("two"))
        injected = false
        try rejects {
            try apply(preview()) { label,_,_ in
                if label.hasPrefix("Applying") && !injected { injected = true; try! put(a,"two","reappeared") }
            }
        }
        try assertTrue(try injected && read(a,"two") == "reappeared" && read(b,"two") == "revision","reappearing source prevents deletion")
        print("PASS – process death, interrupted revision and revert, damaged marker, keep both, ambiguous commit, late source edits and reappearance")
    }
}
