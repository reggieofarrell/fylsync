// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
struct TreeTests {
    static func main() throws {
        try testExecution()
        let empty = try fylsyncTreePlan([:], [:], [:])
        precondition(empty.isEmpty)
        let digests = ["", String(repeating: "e1", count: 32), String(repeating: "20", count: 32), String(repeating: "Dc", count: 32)]
        func stamp(_ i: Int) -> Stamp { Stamp(digest: digests[i], size: 1, token: "sample") }
        var baseline = [String: String]()
        var left = [String: Stamp]()
        var right = [String: Stamp]()
        var oracle = [String: Int32]()
        for b in 0...3 {
            for l in 0...3 {
                for r in 0...3 where b + l + r > 0 {
                    // Vary nesting for both-side, one-side and baseline-only folders.
                    let path = "Project \(b)/Track \(l)/Session \(r)/sample.aif"
                    if b > 0 { baseline[path] = digests[b] }
                    if l > 0 { left[path] = stamp(l) }
                    if r > 0 { right[path] = stamp(r) }
                    oracle[path] = l == r ? 0 : l == b ? (r == 0 ? 3 : 2) : r == b ? (l == 0 ? 4 : 1) : 5
                }
            }
        }
        // Many siblings exercise container growth and pointer stability.
        for i in 0..<3000 {
            let key = "Café/セッション/\(i % 2)/stereo \(i).wav"
            left[key] = stamp(1)
            right[key] = stamp(2)
            baseline[key] = digests[1]
            oracle[key] = 2
        }
        let deep = String(repeating: "a/", count: 127) + "a"
        left[deep] = stamp(1)
        right[deep] = stamp(1)
        oracle[deep] = 0
        let result = try fylsyncTreePlan(baseline,left,right)
        precondition(result == oracle)
        let unicode = try fylsyncTreePlan([:], ["e\u{301}/a": stamp(1)], ["é/a": stamp(1)])
        precondition(unicode == ["é/a": 0])
        let collisions = [
            ("A", "A/file"), ("a", "A"), ("foo/bar", "foo /x"), ("a /b", "a/b"),
            ("Straße/file", "STRASSE/c"), ("é", "É"), ("a", deep + "/a")
        ]
        for (l, r) in collisions {
            do {
                _ = try fylsyncTreePlan([l: digests[1]], [:], [r: stamp(1)])
                fatalError("Missed collision or depth limit")
            } catch is FylSyncError {}
        }
        for path in ["../\u{301}name", "folder/\u{301}name"] {
            do {
                _ = try fylsyncTreePlan([:], [path: stamp(1)], [:])
                fatalError("Missed a separator within a grapheme cluster")
            } catch is FylSyncError {}
        }
        for bad in ["", "x", String(repeating: "0", count: 63) + "\0", String(repeating: "g", count: 64)] {
            do {
                _ = try fylsyncTreePlan(["x": bad], [:], [:])
                fatalError("Missed invalid digest")
            } catch is FylSyncError {}
        }
        print("PASS: Swift tree bridge, \(result.count) rows, empty tree, Unicode, aliases, depth and invalid hashes")
    }
}
