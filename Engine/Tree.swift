// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Return one decision for each file in the union, including baseline-only rows.
/// All endpoints must have completed their scans successfully before this call.
func fylsyncTreePlan(_ baseline: [String: String], _ left: [String: Stamp],
                   _ right: [String: Stamp]) throws -> [String: Int32] {
    let paths = Array(Set(baseline.keys).union(left.keys).union(right.keys))
    var input = Data()
    for path in paths {
        try validatePath(path)
        input.append(contentsOf: path.precomposedStringWithCanonicalMapping.utf8)
        input.append(0)
        for digest in [baseline[path], left[path]?.digest, right[path]?.digest] {
            if let digest {
                guard digest.utf8.count == 64, !digest.utf8.contains(0) else {
                    throw FylSyncError("Invalid digest for \(path). Scan both folders again.")
                }
                input.append(contentsOf: digest.utf8)
            }
            input.append(0)
        }
    }
    var result = [Int32](repeating: 6, count: paths.count)
    let status = input.withUnsafeBytes { bytes in
        result.withUnsafeMutableBufferPointer { decisions in
            fylsync_plan_tree(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                            decisions.baseAddress, decisions.count)
        }
    }
    guard status == 0, result.allSatisfy({ (0...5).contains($0) }) else {
        throw FylSyncError("Cannot safely match these folders. Check for ambiguous names, file and folder collisions, deep paths or invalid digests.")
    }
    return Dictionary(uniqueKeysWithValues: zip(paths, result))
}

private struct FylSyncExecution {
    let toLeft: Bool
    let hasSource: Bool
    let hasPrior: Bool
    let copy: () throws -> Void
    let remove: () throws -> Void
    var invoked = false
    var failure: Error?

    mutating func invoke(_ left: Int32, _ operation: Int32) -> Int32 {
        guard !invoked, left == (toLeft ? 1 : 0) else { return 1 }
        invoked = true
        do {
            switch (operation, hasSource, hasPrior) {
            case (1, true, false), (2, true, true): try copy()
            case (3, false, true): try remove()
            default: return 1
            }
            return 0
        } catch {
            failure = error
            return 1
        }
    }
}

/// Run one resolved operation synchronously. No pointer or closure escapes.
/// A false hasSource with a true hasPrior is an explicit deletion request.
/// Callers must reject missing source information before constructing that request.
func fylsyncExecute(toLeft: Bool, hasSource: Bool, hasPrior: Bool,
                  copy: () throws -> Void, remove: () throws -> Void) throws {
    guard hasSource || hasPrior else { throw FylSyncError("Incomplete sync operation.") }
    try withoutActuallyEscaping(copy) { copy in
        try withoutActuallyEscaping(remove) { remove in
            var request = FylSyncExecution(toLeft: toLeft, hasSource: hasSource, hasPrior: hasPrior,
                                         copy: copy, remove: remove)
            let result = withUnsafeMutablePointer(to: &request) { context in
                fylsync_execute(toLeft ? 1 : 0, hasSource ? 1 : 0, hasPrior ? 1 : 0, context) { raw, left, action in
                    guard let raw else { return 1 }
                    return raw.assumingMemoryBound(to: FylSyncExecution.self).pointee.invoke(left, action)
                }
            }
            if let failure = request.failure { throw failure }
            guard result == 0 && request.invoked else {
                throw FylSyncError("The file operation could not be verified. Stop and review the recovery copies.")
            }
        }
    }
}
