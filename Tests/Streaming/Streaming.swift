// SPDX-License-Identifier: GPL-3.0-only
// The only transport seam here reroutes the Google host to the fixture;
// production URLSession code still parses every HTTP response and header.
import Foundation
import Darwin

#if !FYLSYNC_TESTS
#error("Run Tests/Streaming/check.sh in a dedicated temporary test home.")
#endif

private func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw FylSyncError("Streaming test failed: " + message) }
}

private struct Loopback: DriveTransport {
    let port: Int
    let phase: String
    let offset: Int
    let nonce: String
    let http = DriveHTTP()

    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        guard var parts = request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }),
              parts.scheme == "https", parts.host == "www.googleapis.com", parts.port == nil,
              parts.user == nil, parts.password == nil else {
            throw FylSyncError("Unexpected Drive URL. No request sent.")
        }
        parts.scheme = "http"
        parts.host = "127.0.0.1"
        parts.port = port
        guard let local = parts.url, local.host == "127.0.0.1", local.port == port else {
            throw FylSyncError("Non-loopback request refused.")
        }
        var req = request
        req.url = local
        req.setValue(nonce, forHTTPHeaderField: "X-Fixture")
        req.setValue(phase, forHTTPHeaderField: "X-Phase")
        if phase == "download-crash",
           req.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=\(offset)-") == true {
            _exit(86) // every preceding complete range reached the production adapter
        }
        let response = try http.send(req, limit: limit, cancelled: cancelled)
        if let h = req.value(forHTTPHeaderField: "Content-Range"),
           let start = Int(h.dropFirst(6).prefix(while: { $0.isNumber })), start % (128 << 20) == 0 {
            var rss = rusage()
            getrusage(RUSAGE_SELF, &rss)
            print("Uploaded \(start >> 20) MiB, peak RSS \(rss.ru_maxrss >> 20) MiB")
            fflush(stdout)
        }
        if ["create-crash", "update-crash"].contains(phase), response.status == 308,
           let range = req.value(forHTTPHeaderField: "Content-Range"),
           range.contains("-\(offset - 1)/") {
            _exit(86) // server has committed more than the client has acknowledged
        }
        return response
    }
}

@main enum StreamingTest {
    static func main() {
        alarm(ProcessInfo.processInfo.environment["FYLSYNC_WIDE_TRANSFER"] == "1" ? 720 : 180)
        // Run on a worker queue while processing the macOS main run loop,
        // matching the application. URLSession posts notifications there.
        DispatchQueue(label: "FylSync.streaming").async {
            do { try run(); exit(0) }
            catch {
                FileHandle.standardError.write(Data(("Streaming client: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        while true {
            autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03)) }
        }
    }

    private static func run() throws {
        let args = CommandLine.arguments
        guard args.count == 5, let port = UInt16(args[1]), port > 0, let offset = Int(args[3]), offset > 0 else {
            throw FylSyncError("Expected fixture port, phase, interruption offset and fixture nonce.")
        }
        let base = SyncService.home.deletingLastPathComponent()
        try check(base.lastPathComponent.hasPrefix(".streaming-"), "unexpected test directory")
        let phase = args[2]
        let receiver = phase.hasPrefix("download") || phase.hasPrefix("truncated")
        let name = receiver ? "Receiver" : "Sender"
        let identity = receiver ? "00000000-0000-4000-8000-000000000002" : "00000000-0000-4000-8000-000000000001"
        let job = Job(id: UUID(uuidString: identity)!, name: name,
                      local: base.appendingPathComponent(name).path, remote: "project", isDrive: true)
        let transport = Loopback(port: Int(port), phase: phase, offset: offset, nonce: args[4])
        func session() throws -> Session {
            let local = try Disk(job.local, cancelled: { false })
            let remote = try GoogleDrive(folder: job.remote, transport: transport, access: { "fixture-" + name })
            return Session(job, local, remote, { _, _, _ in }, { false })
        }
        let plan = try session().compare()
        try check(plan.changes.map(\.action) == [receiver ? .download : .upload], "unexpected plan in " + phase)
        try check(plan.changes.first?.path == "block.bin", "extra items in preview")
        if phase == "create-resume" || phase == "update-resume" {
            try check(plan.interrupted, "interrupted upload missing from history")
        }
        let client = try session()
        var stats = [TransferStats]()
        do { _ = try client.execute(plan, [:],statistics:{stats.append($0)}) }
        catch {
            if phase == "truncated-drop" {
                print("Truncated response refused and transfer stopped.")
                exit(87)
            }
            throw error
        }
        try check(phase.hasSuffix("-resume"), "planned interruption failed to fire")
        let size = (plan.changes[0].local ?? plan.changes[0].remote)!.size
        let bytes = (phase == "update-resume" ? 2 : 1) * size - Int64(offset)
        try check(stats.last?.phase == "Verified" && stats.last?.warning == nil, "verification or retention warning")
        try check(stats.last?.transferred == bytes && stats.last?.total == bytes, "incorrect resumed total")
        try check(stats.contains(where:{ $0.fileBytes == offset && $0.fileTotal == size &&
            $0.phase == (receiver ? "Downloading" : "Uploading") && $0.file == "block.bin" }), "missing resume progress")
        try check(stats.contains(where:{ $0.bytesPerSecond > 0 && ($0.remainingSeconds ?? 0) > 0 }), "missing ETA")
        try check(zip(stats,stats.dropFirst()).allSatisfy({ $0.transferred <= $1.transferred }), "counter regressed")
        let final = try session().compare()
        try check(!final.initial && !final.interrupted && final.changes.isEmpty,
                  "new comparison did not converge to verified history")
        try check(final.local.count == 1 && final.local.mapValues(\.digest) == final.remote.mapValues(\.digest),
                  "final byte digests differ")
    }
}
