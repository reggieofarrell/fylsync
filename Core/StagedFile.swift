// A recovery file is pinned from the initial hash until the installation is
// verified. Read it at explicit offsets so a server can acknowledge a prefix.
import Foundation
import CryptoKit
import Darwin

let transferBlock = 8 * 1024 * 1024

final class StagedFile {
    let stamp: Stamp
    private let fd: Int32
    private let url: URL
    private let initial: stat
    private let cancelled: Cancelled

    init(_ url: URL, stamp: Stamp, cancelled: @escaping Cancelled) throws {
        let raw = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard raw >= 0 else { throw FylSyncError("Cannot open recovery copy of \(url.lastPathComponent).") }
        var s = stat()
        guard fstat(raw, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
              s.st_size == stamp.size, s.st_flags & UInt32(SF_DATALESS) == 0 else {
            close(raw)
            throw FylSyncError("Invalid recovery copy of \(url.lastPathComponent).")
        }
        self.fd = raw
        self.url = url
        self.initial = s
        self.cancelled = cancelled
        self.stamp = stamp
        var digest = SHA256()
        var offset: Int64 = 0
        while offset < stamp.size {
            let count = min(transferBlock, Int(stamp.size - offset))
            try autoreleasepool { digest.update(data: try chunk(at: offset, count: count)) }
            offset += Int64(count)
        }
        try check()
        guard hexDigest(digest.finalize()) == stamp.digest else {
            throw FylSyncError("Recovery copy did not verify at \(url.lastPathComponent).")
        }
    }
    deinit { close(fd) }

    func check() throws {
        if cancelled() { throw CancellationError() }
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_dev == initial.st_dev,
              s.st_ino == initial.st_ino, s.st_nlink == 1, s.st_size == initial.st_size,
              s.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
              s.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
              s.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec,
              s.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec else {
            throw FylSyncError("The recovery copy changed. Stopped before continuing.")
        }
    }
    func chunk(at offset: Int64, count: Int) throws -> Data {
        try check()
        guard offset >= 0, (0...transferBlock).contains(count), Int64(count) <= stamp.size - offset else {
            throw FylSyncError("Invalid transfer range.")
        }
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            var done = 0
            while done < count {
                let n = pread(fd, buffer.baseAddress!.advanced(by: done), count - done, offset + Int64(done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw FylSyncError("Unable to read recovery file.") }
                done += n
            }
        }
        try check()
        return data
    }
}
