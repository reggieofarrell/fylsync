// GPL-3.0-only. Linked into the release app so the packaged binary itself can
// be checked without using a real library, opening Keychain or authenticating.
import Foundation
func runFylSyncSelfTest() throws {
    let fm = FileManager.default
    let temp = URL(fileURLWithPath: try safeRoot(fm.temporaryDirectory.path), isDirectory: true)
        .appendingPathComponent("fylsync-check-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
    defer { try? fm.removeItem(at:temp) }
    let left = temp.appendingPathComponent("A"), right = temp.appendingPathComponent("B")
    for dir in [left, right] { try fm.createDirectory(at:dir,withIntermediateDirectories:false) }
    let job = Job(name:"Disposable",local:left.path,remote:right.path,isDrive:false)
    let session = try Session(job, Disk(left.path,cancelled:{false}),Disk(right.path,cancelled:{false}),
                             {_,_,_ in},{false},storage:temp.appendingPathComponent("State"))
    let a = left.appendingPathComponent("Session.bin"), b = right.appendingPathComponent("Session.bin")
    let first = Data("original".utf8), edit = Data("other edit".utf8), update = Data("next".utf8)
    try first.write(to:a)
    let preview = try session.compare()
    guard preview.changes.map(\.action) == [.upload], !fm.fileExists(atPath:b.path) else { throw FylSyncError("Preview check failed.") }
    _ = try session.execute(preview,[:])
    guard try Data(contentsOf:b) == first else { throw FylSyncError("Copy check failed.") }
    try update.write(to:a)
    let stale = try session.compare()
    try edit.write(to:b)
    var rejected = false
    do { _ = try session.execute(stale,[:]) } catch { rejected = true }
    let conflict = try session.compare()
    guard rejected, conflict.changes.map(\.action) == [.conflict], try Data(contentsOf:b) == edit else { throw FylSyncError("Conflict check failed.") }
    let recovery = try session.execute(conflict,[:])
    guard try Data(contentsOf:b) == update, try Data(contentsOf:recovery.appendingPathComponent("Remote/Session.bin")) == edit,
          try session.compare().changes.isEmpty else { throw FylSyncError("Recovery check failed.") }
    try fm.removeItem(at:b)
    let deletion = try session.compare()
    guard deletion.changes.map(\.action) == [.deleteLocal] else { throw FylSyncError("Deletion preview failed.") }
    let vault = try session.execute(deletion,[:])
    guard !fm.fileExists(atPath:a.path), try Data(contentsOf:vault.appendingPathComponent("Local/Session.bin")) == update,
          try session.compare().changes.isEmpty else { throw FylSyncError("Delete recovery failed.") }
    print("FylSync local self-test passed — preview, copy, stale review, conflict, recovery, deletion and final agreement.")
}
