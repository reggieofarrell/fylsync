// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Run Tests/test-restore.sh with isolated storage.")
#endif
import Foundation
import CryptoKit

private let fm = FileManager.default
private let silent: Report = {_,_,_ in}
private let live: Cancelled = {false}
private func check(_ ok: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try ok() else { throw FylSyncError("Restore test failed: " + message) }
}
private func rejects(_ label: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw FylSyncError("Wrongly accepted " + label)
}
@main enum RestoreTests {
    static func main() {
        do { try run() } catch { print(error.localizedDescription); exit(1) }
    }
    static func run() throws {
        let home = SyncService.home, root = home.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("FylSync-restore-"))
        let a = root.appendingPathComponent("Studio")
        let b = root.appendingPathComponent("Laptop")
        let rel = "Samples/Take 01.wav"
        let src = a.appendingPathComponent(rel), peer = b.appendingPathComponent(rel)
        try makePrivate(src.deletingLastPathComponent())
        try makePrivate(b)
        let job = Job(name: "Pair", local: a.path, remote: b.path, isDrive: false, settings: SyncSettings(vaultMode: .full))
        func catalog() throws -> VaultCatalog { try SyncService.vaultContents(job,progress:silent,cancelled:live) }
        @discardableResult func sync() throws -> URL {
            let plan = try SyncService.compare(job,progress:silent,cancelled:live)
            return try SyncService.apply(plan,resolutions:[:],progress:silent,cancelled:live)
        }
        func review(_ v: VaultVersion) throws -> RestorePlan { try SyncService.reviewRestore(v,for:job,cancelled:live) }
        @discardableResult func restore(_ p: RestorePlan) throws -> URL { try SyncService.restore(p,progress:silent,cancelled:live) }
        try check(try catalog().items.isEmpty,"empty vault")
        let original = Data(repeating:0x33,count:transferBlock+773)
        try original.write(to:src)
        let empty = a.appendingPathComponent("Empty.txt")
        try Data().write(to:empty)
        try sync()
        try fm.removeItem(at:peer)
        let deletion = try sync()
        let vault = deletion.appendingPathComponent("Local/" + rel)
        try check(!fm.fileExists(atPath:src.path),"deletion")
        let entries = try catalog().items
        try check(entries.count == 3 && entries[0].deleted && entries[0].path == rel,"deletion comes first")
        let item = entries[0]
        let plan = try review(item)
        try check(!plan.keepsExisting && plan.url.path == src.path,"destination")
        try rejects("cross-pair restore") {
            var foreign = job; foreign.id = UUID()
            _ = try SyncService.reviewRestore(item,for:foreign,cancelled:live)
        }
        try rejects("forged destination") {
            try restore(RestorePlan(job:job,item:item,destination:"../escape"))
        }
        try rejects("concurrent sync") {
            try exclusive(home) { _ = try restore(plan) }
        }
        var stop = false
        try rejects("cancel") {
            try SyncService.restore(plan, progress:{_,n,_ in if n > 0 {stop = true}},cancelled:{stop})
        }
        try check(stop && !fm.fileExists(atPath:src.path),"cancel did not publish")
        let changed = Data("newer local".utf8)
        var injected = false
        try rejects("late local edit") {
            try SyncService.restore(plan,progress:{_,n,_ in
                if n > 0 && !injected { injected = true; try! changed.write(to:src,options:.withoutOverwriting) }
            },cancelled:live)
        }
        try check(try Data(contentsOf:src) == changed,"new file preserved")
        try rejects("stale confirmation") {try restore(plan)}
        let beside = try review(item)
        try check(beside.destination == "Samples/Take 01 (Restored).wav","keep existing")
        try restore(beside)
        try check(try Data(contentsOf:beside.url) == original && Data(contentsOf:src) == changed,"collision")
        try check(try review(item).destination == "Samples/Take 01 (Restored 2).wav","numbered sibling")
        try fm.removeItem(at:beside.url)
        try fm.removeItem(at:src)
        try check(try fm.contentsOfDirectory(atPath:src.deletingLastPathComponent().path).isEmpty,"no leftovers")
        try fm.removeItem(at:src.deletingLastPathComponent())
        try fm.createSymbolicLink(at:src.deletingLastPathComponent(),withDestinationURL:b)
        try rejects("symlink") {try restore(plan)}
        try fm.removeItem(at:src.deletingLastPathComponent())
        let state = home.appendingPathComponent(job.id.uuidString+".state.json")
        let snapshot = try Data(contentsOf:state)
        try restore(plan)
        try check(try Data(contentsOf:src)==original && Data(contentsOf:vault)==original,"byte-accurate recovery")
        try check(try Data(contentsOf:state)==snapshot && !fm.fileExists(atPath:peer.path),"other endpoint and history untouched")
        try check(try SyncService.compare(job, progress:silent,cancelled:live).changes.map(\.action) == [.upload],"manual resync")
        try sync()
        try check(try Data(contentsOf:peer)==original,"full round trip")
        print("PASS – multi-block deletion recovery, identity, lock, cancellation, race, collision, symlink and manual resync")
        let newer = Data("edited remotely".utf8)
        try newer.write(to:peer)
        try sync()
        let other = try catalog().items.first { $0.remote && $0.path==rel && $0.stamp.digest==sha256(newer) }!
        let copied = try restore(review(other))
        try check(try Data(contentsOf:copied)==newer,"remote original")
        try fm.removeItem(at:empty)
        try restore(review(entries.first{$0.path=="Empty.txt"}!))
        try check(try Data(contentsOf:empty).isEmpty,"zero bytes")
        let oldRoot = root.appendingPathComponent("Replaced")
        try fm.moveItem(at:a,to:oldRoot)
        try makePrivate(a)
        try rejects("substituted local root"){try restore(plan)}
        try fm.removeItem(at:a)
        try fm.moveItem(at:oldRoot,to:a)
        let outdated = try review(item)
        try Data(repeating:0x34,count:original.count).write(to:vault)
        try rejects("tampered recovery file"){try restore(outdated)}
        try check(try !catalog().items.contains(item) && catalog().unavailable>0,"invalid run hidden")
        try fm.removeItem(at:deletion)
        try rejects("missing run"){try restore(outdated)}
        print("PASS – remote version, zero bytes, changed root, altered bytes and missing copies")
        if CommandLine.arguments.contains("--large") {
            let name = "Long take.wav", big = a.appendingPathComponent(name)
            let size = 536_871_685
            var expected = SHA256()
            try Data().write(to: big, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: big)
            for offset in stride(from: 0, to: size, by: transferBlock) {
                let block = Data(repeating: UInt8(truncatingIfNeeded: offset / transferBlock), count: min(transferBlock, size - offset))
                expected.update(data: block)
                try handle.write(contentsOf: block)
            }
            try handle.close()
            let digest = hexDigest(expected.finalize())
            try sync()
            try fm.removeItem(at: b.appendingPathComponent(name))
            try sync()
            guard let large = try catalog().items.first(where: { $0.path == name && $0.deleted }) else {
                throw FylSyncError("Missing large recovery copy")
            }
            let target = try review(large)
            var interrupted = false
            try rejects("large restore interrupted") {
                try SyncService.restore(target, progress: { _, copied, _ in
                    if copied >= 268_435_456 { interrupted = true }
                }, cancelled: { interrupted })
            }
            try check(interrupted && !fm.fileExists(atPath: big.path), "large partial file")
            try restore(target)
            let recovered = try Disk(a.path, cancelled: live).scan()[name]
            try check(recovered?.digest == digest && recovered?.size == Int64(size), "large restore content")
            print("PASS – interrupted at 256 MiB, retried and verified 536,871,685 bytes by SHA-256")
        }
    }
}
