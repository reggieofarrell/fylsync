// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// This transport is installed only on a short-lived, explicitly authorized
// diagnostic client. It forwards real HTTP, injecting two local interruptions.
// A strict sequence prevents starting a second upload instead of resuming.
final class TransferProbe: DriveTransport {
    enum Stop: Error { case upload, download, rejected }
    private enum Phase {
        case start, create, status, finish, firstRead, pauseRead, finishRead,
             competingUpload, staleCommit, done
    }

    let base: DriveTransport
    let parent: String
    let name: String
    let total = transferBlock + 773
    private(set) var fileID: String?
    private var phase: Phase = .start
    var competingEditVerified = false

    init(_ base: DriveTransport, parent: String, name: String) {
        self.base = base
        self.parent = parent
        self.name = name
    }

    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        let bad = FylSyncError("Unexpected transfer sequence. The interrupted request did not resume as expected.")
        guard let url = request.url else { throw bad }
        let route = url.path
        let verb = request.httpMethod
        let position = request.value(forHTTPHeaderField: "Content-Range")
        let range = request.value(forHTTPHeaderField: "Range")
        let first = "bytes 0-\(transferBlock - 1)/\(total)"
        let last = "bytes \(transferBlock)-\(total - 1)/\(total)"
        let createRoute = "/upload/drive/v2/files"
        let expectedID = fileID ?? ""
        func forward() throws -> DriveResponse {
            try base.send(request, limit: limit, cancelled: cancelled)
        }
        if verb == "GET" {
            if url.lastPathComponent == "generateIds" {
                struct Allocation: Decodable { let ids: [String] }
                guard phase == .start, fileID == nil else { throw bad }
                let reply = try forward()
                let allocation: Allocation = try driveDecode(reply.checked())
                guard let id = allocation.ids.first, id != parent else { throw bad }
                fileID = id
                return reply
            }
            if let range {
                guard url.lastPathComponent == expectedID, fileID != nil else { throw bad }
                switch phase {
                case .firstRead:
                    guard range == "bytes=0-\(transferBlock - 1)" else { throw bad }
                    phase = .pauseRead
                case .pauseRead:
                    guard range == "bytes=\(transferBlock)-\(total - 1)" else { throw bad }
                    phase = .finishRead
                    throw Stop.download
                case .finishRead:
                    guard range == "bytes=\(transferBlock)-\(total - 1)" else { throw bad }
                    phase = .competingUpload
                default: throw bad
                }
            } else if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "alt" && $0.value == "media" }) == true { throw bad }
            return try forward()
        }
        if verb == "POST", route == createRoute, phase == .start {
            struct NewFile: Decodable {
                struct Parent: Decodable { let id: String }
                let id: String
                let title: String
                let parents: [Parent]
            }
            let meta: NewFile = try driveDecode(request.httpBody ?? Data())
            guard fileID != nil, meta.id == expectedID, meta.title == name,
                  meta.parents.map(\.id) == [parent] else { throw bad }
            phase = .create
            return try forward()
        }
        guard verb == "PUT", fileID != nil else { throw bad }
        if route == createRoute {
            switch phase {
            case .create:
                guard position == first else { throw bad }
                let reply = try forward()
                guard reply.status == 308, reply.range == "bytes=0-\(transferBlock - 1)",
                      reply.location == nil else { throw bad }
                phase = .status
                throw Stop.upload // accepted by Drive but not yet acknowledged locally
            case .status:
                guard position == "bytes */\(total)" else { throw bad }
                phase = .finish
            case .finish:
                guard position == last else { throw bad }
                phase = .firstRead
            default: throw bad
            }
            return try forward()
        }
        guard route == createRoute + "/" + expectedID,
              request.value(forHTTPHeaderField: "If-Match") != nil else { throw bad }
        if phase == .competingUpload {
            if position == first { phase = .staleCommit }
            else if position != nil { throw bad }
            return try forward()
        }
        guard phase == .staleCommit, competingEditVerified, position == last else { throw bad }
        let result = try forward()
        guard result.status == 412 else {
            throw FylSyncError("Drive returned HTTP \(result.status) for the stale final upload block. Expected HTTP 412. Avoid syncing until conditional updates are verified.")
        }
        phase = .done
        throw Stop.rejected
    }
}
