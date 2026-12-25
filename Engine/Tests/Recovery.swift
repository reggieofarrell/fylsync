// SPDX-License-Identifier: GPL-3.0-only
// Run only with ./recovery-test.sh. The job uses two fresh local folders.
import Foundation

@main
enum RecoveryTest {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        precondition(root.lastPathComponent.hasPrefix(".recovery-test-"))
        precondition(SyncService.home.path == root.appendingPathComponent("home").path)
        let left = root.appendingPathComponent("left")
        let right = root.appendingPathComponent("right")
        for url in [left, right] { try fm.createDirectory(at: url, withIntermediateDirectories: false) }

        let job = Job(name: "Disposable", local: left.path, remote: right.path, isDrive: false)
        let noProgress: Report = { _, _, _ in }
        func compare() throws -> Plan {
            try SyncService.compare(job, progress: noProgress, cancelled: { false })
        }
        func apply(_ p: Plan, _ report: @escaping Report) throws {
            _ = try SyncService.apply(p, resolutions: [:], progress: report, cancelled: { false })
        }

        let a = left.appendingPathComponent("mix.wav")
        let b = right.appendingPathComponent("mix.wav")
        let original = Data("original project".utf8)
        try original.write(to: a)
        try original.write(to: b)
        try apply(compare(), noProgress)
        let state = SyncService.home.appendingPathComponent(job.id.uuidString + ".state.json")
        let initialState = try Data(contentsOf: state)
        try fm.removeItem(at: a)
        let p = try compare()
        precondition(p.changes.count == 1 && p.changes[0].action == .deleteRemote)
        var injected = false
        var stopped = false
        do {
            try apply(p) { message, _, _ in
                guard !injected && message.hasPrefix("Applying") else { return }
                let vault = SyncService.vault(for: job)
                guard let runs = try? fm.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil) else { return }
                for run in runs {
                    let backup = run.appendingPathComponent("Remote/mix.wav")
                    if (try? Data(contentsOf: backup)) == original {
                        // Simulate damage to the previous target's only recovery copy
                        // after staging and immediately before the planned delete.
                        try! Data("damaged!".utf8).write(to: backup)
                        injected = true
                    }
                }
            }
        } catch { stopped = true; print("Run stopped:", error.localizedDescription) }
        guard injected else { throw FylSyncError("Test did not inject the failure") }
        guard stopped, (try? Data(contentsOf: b)) == original, (try? Data(contentsOf: state)) == initialState else {
            print("FAIL: recovery copy corrupted, target removed or history advanced")
            exit(1)
        }
        print("PASS: corrupt backup blocked delete. Original and history remained unchanged.")
    }
}
