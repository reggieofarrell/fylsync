// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct VaultVersion: Equatable, Identifiable {
    let jobID: UUID
    let run: String
    let created: UInt64
    let path: String
    let remote: Bool
    let stamp: Stamp
    let deleted: Bool
    var key: String { (remote ? "Remote/" : "Local/") + path }
    var id: String { run + "/" + key }
    var date: Date { Date(timeIntervalSince1970: Double(created) / 1_000_000) }
}

struct VaultCatalog {
    var items = [VaultVersion]()
    var unavailable = 0
    var allocated: Int64 = 0
    var incomplete = false
    var bytes: Int64 { items.reduce(0) { $0 + $1.stamp.size } }
    var runs: Set<String> { Set(items.map(\.run)) }
}

struct RestorePlan: Equatable {
    let job: Job
    let item: VaultVersion
    let destination: String
    var url: URL { URL(fileURLWithPath: job.local).appendingPathComponent(destination) }
    var keepsExisting: Bool { destination != item.path }
}

extension SyncService {
    static func vaultContents(_ job: Job, progress: Report, cancelled: Cancelled) throws -> VaultCatalog {
        try exclusive(home) { try Retention.catalog(job, progress: progress, cancelled: cancelled) }
    }

    static func clearVault(_ job: Job, runs: Set<String>, cancelled: Cancelled) throws {
        guard !runs.isEmpty else { return }
        try exclusive(home) { try Retention.enforce(job, clearing: runs, cancelled: cancelled) }
    }

    static func reviewRestore(_ item: VaultVersion, for job: Job, cancelled: @escaping Cancelled) throws -> RestorePlan {
        try exclusive(home) {
            _ = try Retention.verifiedSource(item, job: job, cancelled: cancelled)
            let disk = try job.openDisk(job.local, cancelled: cancelled)
            try checkRestoreRoot(job, disk: disk)
            return RestorePlan(job: job, item: item, destination: try disk.restoreDestination(for: item.path))
        }
    }

    // Restoration is an exclusive local create. It cannot overwrite either
    // endpoint, consume a recovery copy, advance sync history or contact Drive.
    @discardableResult
    static func restore(_ plan: RestorePlan, progress: @escaping Report, cancelled: @escaping Cancelled) throws -> URL {
        try exclusive(home) {
            let job = plan.job, item = plan.item
            let disk = try job.openDisk(job.local, cancelled: cancelled)
            func checkTarget() throws {
                if cancelled() { throw CancellationError() }
                try checkRestoreRoot(job, disk: disk)
                guard try disk.restoreDestination(for: item.path) == plan.destination else {
                    throw FylSyncError("The destination changed. Review the restore again. Existing files were left in place.")
                }
                try disk.requireAbsent(plan.destination)
            }
            try checkTarget()
            progress("Verifying the saved copy of " + finderPath(item.path), 0, 0)
            let source = try Retention.verifiedSource(item, job: job, cancelled: cancelled)
            let file = try StagedFile(source, stamp: item.stamp, cancelled: cancelled)
            var copied: Int64 = 0
            disk.onChunk = { count in
                copied += count
                progress("Restoring " + finderPath(plan.destination), Int(copied), Int(item.stamp.size))
            }
            let installed = try disk.install(file, to: plan.destination, expected: nil, cache: home) {
                try checkTarget()
                _ = try Retention.verifiedSource(item, job: job, cancelled: cancelled)
            }
            guard installed.size == item.stamp.size, installed.digest == item.stamp.digest else {
                throw FylSyncError("Restored file verification failed. Inspect the local folder and Version Vault.")
            }
            return plan.url
        }
    }
}
