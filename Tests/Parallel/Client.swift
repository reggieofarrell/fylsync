// SPDX-License-Identifier: GPL-3.0-only
// Run the production sync engine against a loopback-only fixture.
import Foundation
import Darwin

#if !FYLSYNC_TESTS
#error("Use Tests/Parallel/check.sh with a disposable test home.")
#endif

private final class Fixture: DriveTransport {
    let port: Int
    let http = DriveHTTP()
    let supportsParallelTransfers: Bool
    let scenario: String

    init(_ port: Int, _ parallel: Bool, _ scenario: String) {
        self.port = port
        supportsParallelTransfers = parallel
        self.scenario = scenario
    }

    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        var req = request
        var u = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        precondition(u.host == "www.googleapis.com" && u.scheme == "https" && u.port == nil)
        u.scheme = "http"
        u.host = "127.0.0.1"
        u.port = port
        req.url = u.url!
        precondition(req.url!.host == "127.0.0.1")
        req.setValue(scenario, forHTTPHeaderField: "X-Case")
        #if SERIAL_BASELINE
        return try DriveHTTP().send(req, limit: limit, cancelled: cancelled)
        #else
        return try http.send(req, limit: limit, cancelled: cancelled)
        #endif
    }
}

@main enum TestParallel {
    static func main() {
        DispatchQueue.global(qos: .userInitiated).async {
            do { try run(); exit(0) }
            catch { print(error.localizedDescription); exit(1) }
        }
        while true { autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) } }
    }

    static func run() throws {
        let root = SyncService.home.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("FylSync-parallel-"))
        let args = CommandLine.arguments
        let phase = args[2], download = phase.hasPrefix("download")
        let fixture = Fixture(Int(args[1])!, args[3] == "parallel", phase)
        let dir = root.appendingPathComponent(download ? "receive" : "send")
        let id = UUID(uuidString: download ? "00000000-0000-4000-8000-000000000002" : "00000000-0000-4000-8000-000000000001")!
        var job = Job(id: id, name: "test", local: dir.path, remote: "project", isDrive: true, settings: SyncSettings(vaultMode: .off))
        #if !SERIAL_BASELINE
        if download {
            let archive = root.appendingPathComponent("Archive")
            try makePrivate(archive)
            job.settings.vaultLocation = try SyncService.location(archive)
        }
        #endif
        let limit = Int64(args[4])!
        let lock = NSLock()
        var stop = false
        func cancelled() -> Bool { lock.withLock { stop } }
        func client() throws -> Session {
            let disk = try Disk(job.local, cancelled: cancelled)
            let drive = try GoogleDrive(folder: job.remote, transport: fixture, access: { "synthetic" }, cancelled: cancelled)
            return Session(job, disk, drive, { _, _, _ in }, cancelled)
        }
        let preview = try client().compare()
        precondition(!preview.changes.isEmpty && preview.changes.allSatisfy { $0.action == (download ? .download : .upload) })
        var last = TransferStats(), peak = 0
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let run = try client().execute(preview, [:], statistics: { stat in
                precondition(stat.transferred >= last.transferred && stat.total <= limit && stat.transferred <= stat.total)
                precondition(stat.fileBytes <= stat.fileTotal)
                #if !SERIAL_BASELINE
                peak = max(peak, stat.activeFiles)
                #endif
                if phase == "download-cancel" && stat.transferred >= 8 << 20 {
                    lock.withLock { stop = true }
                }
                last = stat
            })
            #if !SERIAL_BASELINE
            precondition(!FileManager.default.fileExists(atPath: run.path) && last.warning == nil)
            #endif
        } catch {
            if phase == "upload-fault" && error.localizedDescription.contains("rate limit") ||
                phase == "download-cancel" && cancelled() ||
                phase == "download-corrupt" && error.localizedDescription.contains("did not verify") {
                print("Expected stop during " + phase)
                return
            }
            throw error
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        precondition(!phase.contains("-") && last.phase == "Verified" && last.transferred == last.total)
        if args[5] == "clean" { precondition(last.total == limit) }
        #if !SERIAL_BASELINE
        precondition(peak >= (fixture.supportsParallelTransfers ? 2 : 1) && peak <= (fixture.supportsParallelTransfers ? 4 : 1))
        #endif
        let after = try client().compare()
        precondition(after.changes.isEmpty && !after.interrupted && !after.initial)
        var rss = rusage()
        getrusage(RUSAGE_SELF, &rss)
        print(String(format: "%@ • %d files • %.2fs • %.2f MB/s • %lld MiB peak • %d active • %lld bytes",
                     phase, preview.changes.count, elapsed, Double(last.total)/1e6/elapsed,
                     Int64(rss.ru_maxrss) >> 20, peak, last.total))
    }
}
