// SPDX-License-Identifier: GPL-3.0-only
// Integration probes for the real URLSession-backed DriveHTTP.
import Foundation
import Darwin

private struct ProbeFailed: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

private func require(_ value: Bool, _ reason: String) throws {
    if !value { throw ProbeFailed(reason) }
}

private func expectFailure(_ part: String? = nil, _ action: () throws -> Void) throws {
    do { try action() }
    catch let error as FylSyncError {
        if let part { try require(error.message.contains(part), "Unexpected error: \(error.message)") }
        return
    }
    throw ProbeFailed("Operation should have been refused")
}

private struct Acknowledgment: Decodable { let bytes: Int; let digest: String }

@main
enum TransportTests {
    static func main() {
        guard CommandLine.arguments.count == 2,
              let port = UInt16(CommandLine.arguments[1]), port != 0 else { exit(2) }
        let origin = "http://127.0.0.1:\(port)"
        let transport = DriveHTTP()
        let payload = Data((0..<(4 * 1024 * 1024 + 37)).map { UInt8(truncatingIfNeeded: $0) })
        var failures = 0, passes = 0

        func send(_ path: String, method: String = "GET", body: Data? = nil,
                  limit: Int = 512, timeout: TimeInterval = 6,
                  cancel: () -> Bool = { false }) throws -> DriveResponse {
            guard let url = URL(string: origin + path), url.host == "127.0.0.1" else {
                throw ProbeFailed("Only a loopback origin is allowed")
            }
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = method
            request.setValue("Bearer fixture-only", forHTTPHeaderField: "Authorization")
            request.setValue("fixture/resource", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys")
            if method == "PUT" { request.setValue("\"reviewed\"", forHTTPHeaderField: "If-Match") }
            if let body {
                request.httpBody = body
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            }
            return try transport.send(request, limit: limit, cancelled: cancel)
        }
        func test(_ name: String, _ action: () throws -> Void) {
            do { try action(); passes += 1 }
            catch { failures += 1; print("FAIL: \(name): \(error)") }
        }

        test("download bytes and SHA-256") {
            let data = try send("/download", limit: payload.count).checked()
            try require(data == payload && sha256(data) == sha256(payload), "download mismatch")
        }
        test("zero-byte file") {
            let bytes = try send("/empty", limit: 0).checked()
            try require(bytes.isEmpty, "nonempty")
        }
        for (path, method, status) in [("/upload","POST",201),("/replace","PUT",200)] {
            test(method + " bytes and independent server SHA-256") {
                let response = try send(path, method: method, body: payload)
                try require(response.status == status,"wrong status")
                let ack: Acknowledgment = try driveDecode(response.checked())
                try require(ack.bytes == payload.count && ack.digest == sha256(payload), "server upload mismatch")
            }
        }
        test("unacknowledged upload") {
            try expectFailure { _ = try send("/ambiguous", method: "POST", body: payload).checked() }
        }
        test("chunked download at exact limit") {
            let bytes = try send("/chunked", limit: 7).checked()
            try require(bytes == Data("abcdefg".utf8), "chunk data changed")
        }
        for path in ["/declared-oversize", "/chunked-oversize", "/oversized-error"] {
            test("response limit " + path) {
                try expectFailure("more data") { _ = try send(path, limit: 6) }
            }
        }
        test("unknown-length download with MIME type") {
            let bytes = try send("/unknown-length", limit: 7).checked()
            try require(bytes == Data("abcdefg".utf8), "unknown-length body changed")
        }
        test("decompressed body exceeds cap") {
            try expectFailure("more data") { _ = try send("/compressed-oversize", limit: 128) }
        }
        for path in ["/truncated","/chunked-truncated","/invalid-http","/headerless-json"] {
            test("invalid or incomplete HTTP " + path) {
                try expectFailure { _ = try send(path).checked() }
            }
        }
        test("malformed metadata") {
            let raw = try send("/malformed-json").checked()
            try expectFailure("metadata") { let _: Acknowledgment = try driveDecode(raw) }
        }
        for code in [301,302,303,307,308] {
            test("reject redirect \(code)") {
                let write = code == 307 || code == 308
                let response = try send("/redirect/\(code)", method: write ? "POST" : "GET",
                                        body: write ? Data("synthetic".utf8) : nil)
                try require(response.status == code, "redirect was not returned")
                try expectFailure { _ = try response.checked() }
            }
        }
        for code in [204,206,401,403,404,409,412,429,500,503] {
            test("status \(code)") {
                let response = try send("/status/\(code)", limit: code == 206 ? 32 : 1)
                try require(response.status == code, "wrong status")
                try expectFailure { _ = try response.checked() }
            }
        }
        test("partial content obeys the exact byte budget") {
            try expectFailure("more data") { _ = try send("/status/206", limit: 1) }
        }
        test("cancel before send") {
            try expectFailure("Cancelled") { _ = try send("/pre-cancel", cancel: { true }) }
        }
        test("cancel while receiving") {
            let start = ProcessInfo.processInfo.systemUptime
            try expectFailure("Cancelled") {
                _ = try send("/cancel", cancel: { ProcessInfo.processInfo.systemUptime - start > 0.25 })
            }
            try require(ProcessInfo.processInfo.systemUptime - start < 3, "cancel ignored")
        }
        test("request timeout") {
            let start = ProcessInfo.processInfo.systemUptime
            try expectFailure { _ = try send("/slow", timeout: 0.4) }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            try require(elapsed > 0.15 && elapsed < 3, "deadline mismatch \(elapsed)s")
        }
        print("DriveHTTP loopback probes: \(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }
}
