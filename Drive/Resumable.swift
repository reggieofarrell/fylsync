// Google resumable media protocol. Never guess the committed offset, and
// never put the session URI (a capability) in an error, log or recovery folder.
import Foundation
import Darwin

struct DriveUpload {
    let transport: DriveTransport
    let cancelled: Cancelled
    let checkpoint: URL
    let route: String
    let total: Int64

    private struct Record: Codable {
        let id: String
        let location: String
        let checksum: String
    }
    private func checksum(_ id: String, _ uri: String) throws -> String {
        sha256(try JSONEncoder().encode([checkpoint.lastPathComponent, id, uri]))
    }
    private func validate(_ location: String) throws -> URL {
        // Reject redirects, fragments, alternate origins, userinfo, path
        // escapes, duplicate parameters and incomplete session addresses.
        guard location.utf8.count <= 16384,
              location.hasPrefix("https://www.googleapis.com/upload/drive/v2/" + route + "?"),
              let parts = URLComponents(string: location), parts.fragment == nil,
              let url = parts.url, url.absoluteString == location,
              let query = parts.queryItems, Set(query.map(\.name)).count == query.count,
              query.first(where: { $0.name == "uploadType" })?.value == "resumable",
              let token = query.first(where: { $0.name == "upload_id" })?.value, !token.isEmpty else {
            throw FylSyncError("Invalid Drive upload session address. No data was sent to it.")
        }
        return url
    }
    func save(_ response: DriveResponse, id: String) throws -> URL {
        _ = try response.checked()
        guard response.status == 200, let uri = response.location else {
            throw FylSyncError("Drive did not issue an upload session.")
        }
        let url = try validate(uri)
        let record = try Record(id: id, location: uri, checksum: checksum(id, uri))
        try persist(JSONEncoder().encode(record), checkpoint)
        return url
    }
    func restore() throws -> (id: String, url: URL)? {
        var st = stat()
        guard lstat(checkpoint.path, &st) == 0 else {
            if errno == ENOENT { return nil }
            throw FylSyncError("Unable to check for a saved Drive transfer.")
        }
        let invalid = FylSyncError("Invalid Drive transfer checkpoint. Check the private transfer cache.")
        let f = try Descriptor(open(checkpoint.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK), "upload checkpoint")
        let info = try f.info()
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0, (1...65536).contains(info.st_size) else { throw invalid }
        var bytes = Data(count: Int(info.st_size))
        let n = bytes.withUnsafeMutableBytes { pread(f.raw, $0.baseAddress, $0.count, 0) }
        guard n == bytes.count, let record = try? JSONDecoder().decode(Record.self, from: bytes),
              try record.checksum == checksum(record.id, record.location) else { throw invalid }
        return (record.id, try validate(record.location))
    }

    func send(_ request: URLRequest, url: URL, offset: Int64, bytes: Data?) throws -> DriveResponse {
        var req = request
        req.url = url
        req.httpMethod = "PUT"
        req.httpBody = bytes ?? Data()
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(String(bytes?.count ?? 0), forHTTPHeaderField: "Content-Length")
        let range = bytes.map { "\(offset)-\(offset + Int64($0.count) - 1)" } ?? "*"
        req.setValue("bytes \(range)/\(total)", forHTTPHeaderField: "Content-Range")
        try driveCheck(cancelled)
        return try transport.send(req, limit: transferBlock, cancelled: cancelled)
    }

    // A 308 *without* a Location is a protocol acknowledgment. A range can
    // end in mid-block if the connection died before the whole block arrived.
    func offset(_ reply: DriveResponse, sentThrough end: Int64, after previous: Int64) throws -> Int64 {
        guard reply.status == 308, reply.location == nil else {
            _ = try reply.checked()
            throw FylSyncError("Unexpected upload response.")
        }
        let bad = FylSyncError("Drive acknowledged an invalid upload range. Transfer stopped.")
        guard let range = reply.range else {
            guard previous < 0 else { throw bad }
            return 0
        }
        let prefix = "bytes=0-"
        let suffix = range.dropFirst(prefix.count)
        guard range.hasPrefix(prefix), let last = Int64(suffix), last >= 0, String(last) == suffix,
              last < total - 1, last < end, last + 1 > previous else { throw bad }
        return last + 1
    }
}
