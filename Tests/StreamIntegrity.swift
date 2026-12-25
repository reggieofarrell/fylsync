// SPDX-License-Identifier: GPL-3.0-only
// Fault injection only in the caller's fresh Scale test folder.
import Foundation
import Darwin

func testStreamIntegrity(root: URL) throws {
    precondition(root.lastPathComponent.hasPrefix("FylSync-scale-"))
    let fm = FileManager.default
    let origin = root.appendingPathComponent("fault-source")
    let target = root.appendingPathComponent("fault-target")
    let recovery = root.appendingPathComponent("fault-vault")
    for dir in [origin, target, recovery] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
    let filename = "fixture.bin"
    let sourceFile = origin.appendingPathComponent(filename)
    let stageURL = recovery.appendingPathComponent(filename)
    let destination = target.appendingPathComponent(filename)
    let old = Data("original".utf8)
    try old.write(to: destination)
    _ = try Scale.generate(sourceFile, size: 10 * Scale.mib + 71, seed: 12)
    let input = try Disk(origin.path, cancelled: { false })
    let output = try Disk(target.path, cancelled: { false })
    let stamp = try input.scan()[filename]!
    let prior = try output.scan()[filename]!
    func refused(_ label: String, cancelled: Bool = false, _ action: () throws -> Void) throws {
        do { try action() }
        catch is CancellationError where cancelled { return }
        catch is FylSyncError where !cancelled { return }
        throw FylSyncError("Expected rejection of \(label).")
    }
    func targetIntact() throws {
        try Scale.require(try fm.contentsOfDirectory(atPath: target.path) == [filename], "temporary file residue")
        try Scale.require(try Data(contentsOf: destination) == old, "existing target damaged")
    }
    var checks = 0
    let interrupt = { () -> Bool in checks += 1; return checks >= 6 }
    let cancelledSource = try Disk(origin.path, cancelled: interrupt)
    try refused("interrupted capture", cancelled: true) {
        try cancelledSource.capture(filename, expected: stamp, stage: stageURL, cache: recovery)
    }
    try Scale.require(try fm.contentsOfDirectory(atPath: recovery.path).isEmpty, "partial capture published")
    try input.capture(filename, expected: stamp, stage: stageURL, cache: recovery)
    let staged = try StagedFile(stageURL, stamp: stamp, cancelled: { false })
    let interrupted = try Disk(target.path, cancelled: interrupt)
    checks = 0
    try refused("interrupted install", cancelled: true) {
        try interrupted.install(staged, to: filename, expected: prior, cache: recovery, recheck: {})
    }
    try targetIntact()
    checks = 0
    try refused("interrupted byte comparison", cancelled: true) {
        try cancelledSource.compareToStage(filename, expected: stamp, stage: stageURL)
    }
    try refused("lost permission during final recheck") {
        try output.install(staged, to: filename, expected: prior, cache: recovery) {
            throw FylSyncError("Deliberate final recheck failure.")
        }
    }
    try targetIntact()
    var reachedCommit = false
    try refused("mutated stage after hashing") {
        try output.install(staged, to: filename, expected: prior, cache: recovery) {
            let fd = try Descriptor(open(stageURL.path, O_RDWR | O_NOFOLLOW_ANY), filename)
            var byte: UInt8 = 0x7e
            try Scale.require(pwrite(fd.raw, &byte, 1, stamp.size-1) == 1, "stage injection")
            reachedCommit = true
        }
    }
    try Scale.require(reachedCommit, "stage changed only at final commit")
    try targetIntact()
    try refused("corrupt stage before install") {
        _ = try StagedFile(stageURL, stamp: stamp, cancelled: { false })
    }
    try refused("source reappeared before delete") {
        try output.remove(filename, expected: prior) { throw FylSyncError("Source reappeared.") }
    }
    try targetIntact()
    try refused("target changed before delete") {
        try output.remove(filename, expected: prior) { try Data("concurrent edit".utf8).write(to: destination, options: .atomic) }
    }
    try Scale.require(try Data(contentsOf: destination) == Data("concurrent edit".utf8), "concurrent edit lost")
    Scale.report("PASS – interrupted capture, install and byte comparison, final source/target checks, changed stage, no partial publication.")
}
