import Foundation
import Darwin

struct DriveOffline: LocalizedError {
    var errorDescription: String? { "Offline. Check your connection and try again." }
}

struct DriveResponse {
    let status: Int
    let body: Data
    var location: String? = nil
    var range: String? = nil
    var contentRange: String? = nil

    func checked() throws -> Data {
        switch status {
        case 200...201: return body
        case 401: throw FylSyncError("Google authorization expired. Reconnect Google Drive.")
        case 403: throw FylSyncError("Drive denied the operation. Check folder permissions, API access and quota.")
        case 404, 409, 412: throw FylSyncError("Drive changed or the item is unavailable. Compare again.")
        case 429: throw FylSyncError("Drive rate limit reached. Wait, then compare again.")
        default: throw FylSyncError("Drive request failed (HTTP \(status)). Compare again before retrying.")
        }
    }
}

// A transport must explicitly support simultaneous independent requests.
// Diagnostics and serial test doubles retain their original ordering.
protocol DriveTransport {
    var supportsParallelTransfers: Bool { get }
    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse
}

extension DriveTransport {
    var supportsParallelTransfers: Bool { false }
}

func driveCheck(_ cancelled: () -> Bool) throws {
    if cancelled() { throw FylSyncError("Cancelled. Compare again before continuing.") }
}

final class DriveHTTP: DriveTransport {
    let supportsParallelTransfers = true
    // One ephemeral session per transport. Do not carry credentials
    // through redirects, cache project bytes, or retry ambiguous writes.
    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let limit: Int
        let finished = DispatchSemaphore(value: 0)
        var status = 0
        var body = Data()
        var location: String?
        var range: String?
        var contentRange: String?
        var failed = false
        var offline = false
        var oversized = false

        init(limit: Int) { self.limit = limit }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            // URLSession can reinterpret an invalid status line as an
            // HTTP/0.9 body with a synthetic 200. Drive always sends headers.
            guard let http = response as? HTTPURLResponse, !http.allHeaderFields.isEmpty,
                  !(200...201).contains(http.statusCode) ||
                  ["Content-Type","Content-Length","Transfer-Encoding"].contains(where: {
                      http.value(forHTTPHeaderField: $0)?.isEmpty == false
                  }) else {
                status = 0
                completionHandler(.cancel)
                return
            }
            status = http.statusCode
            location = http.value(forHTTPHeaderField: "Location")
            range = http.value(forHTTPHeaderField: "Range")
            contentRange = http.value(forHTTPHeaderField: "Content-Range")
            let length = response.expectedContentLength
            oversized = length > byteLimit
            // Avoid repeated allocation and copying while receiving several
            // large responses together. Unknown lengths still grow under the cap.
            if !oversized, length > 0, length <= transferBlock {
                body.reserveCapacity(Int(length))
            }
            completionHandler(oversized ? .cancel : .allow)
        }

        private var byteLimit: Int { (200...201).contains(status) || status == 206 ? limit : 64 * 1024 }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if data.count > byteLimit - body.count {
                oversized = true
                dataTask.cancel()
            } else { body.append(data) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let code = (error as? URLError)?.code {
                offline = [.notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed].contains(code)
            }
            failed = error != nil
            finished.signal()
        }
    }

    // The serial URLSession delegate queue delivers each task's callbacks in order.
    // The lock protects registration by worker threads and removal on completion.
    private final class Router: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var pending = [Int: Receiver]()
        func register(_ task: URLSessionTask, _ value: Receiver) {
            lock.lock(); defer { lock.unlock() }
            pending[task.taskIdentifier] = value
        }
        func receiver(_ task: URLSessionTask, remove: Bool = false) -> Receiver? {
            lock.lock(); defer { lock.unlock() }
            if remove { return pending.removeValue(forKey: task.taskIdentifier) }
            return pending[task.taskIdentifier]
        }
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let sink = receiver(dataTask) else { completionHandler(.cancel); return }
            sink.urlSession(session, dataTask: dataTask, didReceive: response, completionHandler: completionHandler)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            receiver(dataTask)?.urlSession(session, dataTask: dataTask, didReceive: data)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            receiver(task, remove: true)?.urlSession(session, task: task, didCompleteWithError: error)
        }
    }
    private let router = Router()
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1800
        session = URLSession(configuration: config, delegate: router, delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        try driveCheck(cancelled)
        let receiver = Receiver(limit: limit)
        // CFNetwork can retain completed in-memory request bodies long after
        // the response. Spool a single bounded media block to an exclusive
        // 0600 file instead. Never spool OAuth credentials or JSON metadata.
        var spool: URL?
        defer { if let spool { _ = unlink(spool.path) } }
        let task: URLSessionTask
        if let bytes = request.httpBody, bytes.count >= 64 * 1024,
           request.url?.path.hasPrefix("/upload/drive/v2/") == true {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("FylSync-block-" + UUID().uuidString)
            let fd = open(file.path, O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_WRONLY, 0o600)
            guard fd >= 0 else { throw FylSyncError("Cannot stage a private upload block.") }
            spool = file
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: bytes)
                try handle.close()
            } catch { throw FylSyncError("Cannot write the upload block. Check local free space.") }
            var head = request
            head.httpBody = nil
            head.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length")
            task = session.uploadTask(with: head, fromFile: file)
        } else {
            task = session.dataTask(with: request)
        }
        router.register(task, receiver)
        defer { task.cancel() }
        task.resume()
        let deadline = DispatchTime.now() + .seconds(1805)
        while receiver.finished.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
            try driveCheck(cancelled)
            if DispatchTime.now() > deadline {
                throw FylSyncError("Drive timed out. Compare again to check whether changes arrived.")
            }
        }
        if receiver.offline { throw DriveOffline() }
        if receiver.oversized { throw FylSyncError("Drive returned more data than expected. Compare again.") }
        guard !receiver.failed, receiver.status > 0 else {
            throw FylSyncError("Drive connection failed. Check your network and compare again.")
        }
        return DriveResponse(status: receiver.status, body: receiver.body, location: receiver.location,
                             range: receiver.range, contentRange: receiver.contentRange)
    }
}

func driveDecode<T: Decodable>(_ data: Data) throws -> T {
    do { return try JSONDecoder().decode(T.self, from: data) }
    catch { throw FylSyncError("Drive returned incomplete or invalid metadata. Compare again.") }
}
