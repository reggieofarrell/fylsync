// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// One joined group per sequence of independent operations. Only the scheduler
// updates progress counts and agreement maps. A failed worker closes the queue
// and cancels its siblings before the caller records the partial result.
final class TransferPool {
    static let limit = 4
    private let lock = NSLock()
    private var next: Int
    private var error: Error?

    private init(_ first: Int) { next = first }

    static func run(_ indices: Range<Int>, drive: GoogleDrive?,
                    starting: (Int) throws -> Void,
                    perform: (Int, GoogleDrive?, Int) throws -> Void,
                    confirmed: (Int) throws -> Void) throws {
        guard let drive, drive.allowsParallelTransfers, indices.count > 1 else {
            for i in indices {
                try starting(i)
                try autoreleasepool { try perform(i, drive, 0) }
                try confirmed(i)
            }
            return
        }
        let pool = TransferPool(indices.lowerBound)
        let workers = (0..<min(limit, indices.count)).map { _ in
            GoogleDrive(workerFor: drive, stopped: { pool.lock.withLock { pool.error != nil } })
        }
        DispatchQueue.concurrentPerform(iterations: workers.count) { lane in
            while true {
                do {
                    let index: Int? = try pool.lock.withLock {
                        guard pool.error == nil, pool.next < indices.upperBound else { return nil }
                        let i = pool.next
                        try starting(i)
                        pool.next += 1
                        return i
                    }
                    guard let index else { return }
                    try autoreleasepool { try perform(index, workers[lane], lane) }
                    // Count even an in-flight operation that completed just
                    // after another lane failed. Never infer a contiguous prefix.
                    try pool.lock.withLock { try confirmed(index) }
                } catch {
                    pool.lock.withLock { if pool.error == nil { pool.error = error } }
                    return
                }
            }
        }
        if let error = pool.error { throw error }
    }
}
