// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private enum Failure: Error { case copy, remove }

func testExecution() throws {
    for left in [true, false] {
        for source in [true, false] {
            for prior in [true, false] {
                for fail in [true, false] {
                    var events = [String]()
                    var success = false
                    do {
                        try fylsyncExecute(toLeft: left, hasSource: source, hasPrior: prior, copy: {
                            events.append("copy")
                            if fail { throw Failure.copy }
                        }, remove: {
                            events.append("remove")
                            if fail { throw Failure.remove }
                        })
                        success = true
                    } catch Failure.copy {
                        precondition(source && fail)
                    } catch Failure.remove {
                        precondition(!source && prior && fail)
                    } catch is FylSyncError {
                        precondition(!source && !prior)
                    }
                    precondition(success == ((source || prior) && !fail))
                    let expected = source ? ["copy"] : prior ? ["remove"] : []
                    precondition(events == expected)
                }
            }
        }
    }
    // Independent request contexts even if a callback dispatches another operation.
    var nested = [Int]()
    try fylsyncExecute(toLeft: true, hasSource: true, hasPrior: true, copy: {
        nested.append(1)
        try fylsyncExecute(toLeft: false, hasSource: false, hasPrior: true, copy: {
            preconditionFailure("Unexpected nested copy")
        }, remove: {
            nested.append(2)
        })
        nested.append(3)
    }, remove: {
        preconditionFailure("Overwrite cannot remove")
    })
    precondition(nested == [1,2,3])
    print("PASS: Swift callback selection, typed error propagation, overwrite never removes, nested dispatch")
}
