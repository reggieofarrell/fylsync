// SPDX-License-Identifier: GPL-3.0-only
// Protocol faults and interrupted retries on small, synthetic in-memory fixtures.
import Foundation

private final class FaultServer: DriveTransport {
    let base = FixtureDrive()
    var active = ""
    var ids = [String]()
    var uploads = [Int]()
    var downloads = [Int]()
    var payload = Data()
    var fault = ""
    var probes = 0
    var afterBlock: (() -> Void)?
    var done = 0
    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        let url = request.url!
        let params = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func param(_ name: String) -> String? { params.first { $0.name == name }?.value }
        let body = request.httpBody ?? Data()
        func reply(_ status: Int, _ bytes: Data = Data()) -> DriveResponse {
            DriveResponse(status: status, body: bytes)
        }
        func ack() -> DriveResponse {
            DriveResponse(status: 308, body: Data(), range: payload.isEmpty ? nil : "bytes=0-\(payload.count-1)")
        }
        if param("uploadType") == "resumable" {
            if param("upload_id") == nil {
                let obj = try JSONSerialization.jsonObject(with: body) as! [String:Any]
                active = obj["id"] as? String ?? "als"
                if active == "als" { precondition(request.value(forHTTPHeaderField: "If-Match") == base.items["als"]!.tag) }
                ids.append(active)
                payload.removeAll()
                let uri = "https://www.googleapis.com" + url.path + "?uploadType=resumable&upload_id=fake\(ids.count)"
                return DriveResponse(status: 200, body: Data(), location: uri)
            }
            precondition(param("upload_id") == "fake\(ids.count)")
            let range = request.value(forHTTPHeaderField: "Content-Range")!
            if range.hasPrefix("bytes */") {
                probes += 1
                precondition(body.isEmpty)
                if fault == "expired" { fault = ""; return reply(404) }
                return ack()
            }
            let n = payload.count
            let size = Int(range.split(separator: "/").last!)!
            precondition(range == "bytes \(n)-\(n+body.count-1)/\(size)" && body.count <= transferBlock)
            uploads.append(n)
            if fault == "partial" || fault == "empty" {
                payload.append(body.prefix(fault == "partial" ? 1234567 : 0))
                fault = ""
                throw FylSyncError("Dropped connection")
            }
            if fault == "stale" { return reply(412) }
            payload.append(body)
            if payload.count < size {
                afterBlock?()
                return ack()
            }
            done += 1
            let prior = base.items[active]?.version ?? 0
            base.items[active] = .init(id: active, parent: "shared", title: "Set.als", bytes: payload, version: prior+1)
            var get = URLRequest(url: URL(string:"https://www.googleapis.com/drive/v2/files/" + active + "?supportsAllDrives=true")!)
            get.allHTTPHeaderFields = request.allHTTPHeaderFields
            return try base.send(get, limit: limit, cancelled: cancelled)
        }
        if let raw = request.value(forHTTPHeaderField: "Range") {
            let media = base.items[url.lastPathComponent]!.bytes!
            let bits = raw.dropFirst(6).split(separator: "-")
            let start = Int(bits[0])!, end = Int(bits[1])!
            downloads.append(start)
            precondition(limit == end-start+1 && limit <= transferBlock)
            if fault == "drop" && start > 0 { throw FylSyncError("Drop second range") }
            var bytes = media.subdata(in: start..<(end+1))
            if fault == "truncate" { bytes.removeLast() }
            let header = "bytes \(start)-\(end)/\(media.count)"
            return DriveResponse(status: fault == "ignored" ? 200 : 206, body: bytes,
                                 contentRange: fault == "malformed" ? header + "9" : header)
        }
        return try base.send(request, limit: limit, cancelled: cancelled)
    }
}

func testResumeFaults(_ temp: URL) throws {
    let fm = FileManager.default
    let source = temp.appendingPathComponent("test-data")
    let data = Data(repeating: 73, count: transferBlock + 157)
    try data.write(to: source)
    let stamp = Stamp(digest: sha256(data), size: Int64(data.count), token: "synthetic")
    let staged = try StagedFile(source, stamp: stamp, cancelled: {false})
    func dir() throws -> URL {
        let url = temp.appendingPathComponent(UUID().uuidString)
        try makePrivate(url)
        return url
    }
    func refused<T>(_ run: () throws -> T) throws {
        do { _ = try run() } catch is FylSyncError { return }
        throw FylSyncError("Unexpected success in interrupted-transfer tests")
    }
    func drive(_ server: FaultServer) throws -> GoogleDrive {
        try GoogleDrive(folder: "https://drive.google.com/drive/folders/shared?resourcekey=key1",
                        transport: server, access: {"fixture"})
    }
    let bad = FaultServer()
    let path = "Set.als"
    let check = DriveUpload(transport: bad, cancelled: {false}, checkpoint: try dir().appendingPathComponent("test.upload"),
                            route: "files", total: 5000000000)
    let good = "https://www.googleapis.com/upload/drive/v2/files?uploadType=resumable&upload_id=fixture"
    for uri in [good.replacingOccurrences(of:"https",with:"http"), good + "#fragment",
                good.replacingOccurrences(of:"googleapis.com",with:"googleapis.com.invalid"),
                good.replacingOccurrences(of:"/files?",with:"/files/other?"), good+"&upload_id=duplicate"] {
        try refused { try check.save(DriveResponse(status:200, body:Data(), location:uri), id:"allocated1") }
    }
    _ = try check.save(DriveResponse(status:200, body:Data(), location:good), id:"allocated1")
    let restored = try check.restore()
    precondition(restored?.url.absoluteString == good)
    try Data("damage".utf8).write(to:check.checkpoint)
    try refused { try check.restore() }
    for range in ["bytes=1-20","bytes=0--1","bytes=0-7,10-20","bytes=0-40","bytes=0-9","bytes=0-9223372036854775807"] {
        try refused { try check.offset(DriveResponse(status:308,body:Data(),range:range),sentThrough:40,after:10) }
    }
    let wide = try check.offset(DriveResponse(status:308,body:Data(),range:"bytes=0-4294967300"),sentThrough:5000000000,after:-1)
    precondition(wide == 4294967301)
    for scenario in ["partial","empty","expired","stale","race","new-source","cancel"] {
        let cache = try dir()
        let server = FaultServer()
        if ["stale","race"].contains(scenario) == false { server.base.items["als"] = nil }
        let prior = try drive(server).scan()[path]
        var stopped = false
        if scenario == "race" { server.afterBlock = { server.base.items["als"]!.version += 1 } }
        else if scenario == "cancel" { server.afterBlock = { stopped = true } }
        else { server.fault = scenario == "stale" ? "stale" : (scenario == "empty" ? "empty" : "partial") }
        func attempt(_ file: StagedFile) throws -> Stamp {
            let client = try GoogleDrive(folder:"https://drive.google.com/drive/folders/shared?resourcekey=key1",
                                         transport:server, access:{"fixture"}, cancelled:{stopped})
            return try client.install(file, to:path, expected:prior, cache:cache, recheck:{})
        }
        try refused { try attempt(staged) }
        precondition(server.done == 0 && server.uploads == [0])
        if prior != nil { precondition(server.base.items["als"]?.bytes == Data([1,2,3])); continue }
        stopped = false
        server.afterBlock = nil
        if scenario == "expired" { server.fault = "expired" }
        let second = try StagedFile(source, stamp: Stamp(digest:stamp.digest,size:stamp.size,
                                        token:scenario == "new-source" ? "changed" : stamp.token), cancelled:{false})
        let result = try attempt(second)
        precondition(result.digest == stamp.digest && server.done == 1 && server.payload == data)
        precondition(server.uploads[1] == (scenario == "partial" ? 1234567 : scenario == "cancel" ? transferBlock : 0))
        precondition(server.probes == (scenario == "new-source" ? 0 : 1))
        if scenario == "expired" { precondition(server.ids == ["allocated1","allocated1"]) }
        if scenario == "new-source" { precondition(server.ids == ["allocated1","allocated2"]) }
    }
    // The simple/resumable boundary differs from the download block size.
    for length in [5_000_000, 5_000_001, transferBlock, transferBlock + 1, 2 * transferBlock] {
        let cache = try dir()
        let chunk = Data(repeating: 46, count: length)
        let input = cache.appendingPathComponent("source.bin")
        let output = cache.appendingPathComponent("verified.bin")
        try chunk.write(to:input)
        let mark = Stamp(digest:sha256(chunk),size:Int64(length),token:"threshold")
        let file = try StagedFile(input,stamp:mark,cancelled:{false})
        let server = FaultServer()
        server.base.items["als"] = nil
        let result = try drive(server).install(file,to:path,expected:nil,cache:cache,recheck:{})
        precondition(result.digest == mark.digest && result.size == mark.size)
        precondition(server.uploads == (length <= 5_000_000 ? [] : length <= transferBlock ? [0] : [0,transferBlock]))
        try drive(server).capture(path,expected:result,stage:output,cache:cache)
        precondition(server.downloads == (length <= transferBlock ? [] : [0,transferBlock]))
        let saved = try Data(contentsOf:output)
        precondition(saved == chunk)
    }
    print("PASS – exact upload threshold, one byte above, full 8 MiB, one-byte tail and exact multiple.")
    for fault in ["ignored","truncate","malformed","drop","bad-prefix","no-hash"] {
        let cache = try dir(), stage = temp.appendingPathComponent(UUID().uuidString)
        let server = FaultServer()
        server.base.items["als"]!.bytes = data
        server.base.noChecksum = fault == "no-hash"
        let expected = try drive(server).scan()[path]!
        precondition(expected.digest == stamp.digest)
        func attempt() throws { try drive(server).capture(path,expected:expected,stage:stage,cache:cache) }
        server.fault = fault == "bad-prefix" ? "drop" : fault
        if fault != "no-hash" {
            try refused { try attempt() }
            precondition(!fm.fileExists(atPath:stage.path))
        }
        server.fault = ""
        if fault == "bad-prefix" || fault == "drop" {
            let part = try fm.contentsOfDirectory(at:cache,includingPropertiesForKeys:nil).first!
            let writer = try FileHandle(forWritingTo:part)
            if fault == "drop" { try writer.seekToEnd() }
            try writer.write(contentsOf:Data([2,9,8]))
            try writer.close()
            if fault == "bad-prefix" {
                try refused { try attempt() }
                precondition(!fm.fileExists(atPath:stage.path) && !fm.fileExists(atPath:part.path))
            }
        }
        server.downloads = []
        try attempt()
        precondition(server.downloads.first == (fault == "drop" ? transferBlock : 0))
        let complete = try Data(contentsOf:stage)
        precondition(complete == data)
    }
    print("PASS – upload offset >4 GiB, untrusted locations, corrupt checkpoints, invalid acknowledgments, partial and empty commits, expiration, cancellation, revision races, changed sources, damaged prefixes, torn tails, missing checksums and range faults.")
}
