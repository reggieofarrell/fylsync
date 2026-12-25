// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Match the same project-relative names on both sides and in saved history.
// A slash starts a path at the pair root. A plain component matches anywhere.
// The state sets make even hostile runs of '*' and '**' bounded.
struct Exclusions {
    private struct Pattern {
        let names: [String]
        let folder: Bool
        let anchored: Bool
        init(_ rule: String) {
            names = foldName(rule).split(separator: "/").map(String.init)
            folder = rule.hasSuffix("/")
            anchored = rule.hasPrefix("/") || names.count > 1
        }
        private func matches(_ name: String, _ pat: String) -> Bool {
            if !pat.contains("*") && !pat.contains("?") && !pat.contains("\\") { return pat == name }
            let p = Array(pat), s = Array(name)
            var i = 0, j = 0, star = -1, end = 0
            while i < s.count {
                if j < p.count && p[j] == "*" { star = j; j += 1; end = i }
                else if j + 1 < p.count && p[j] == "\\" && p[j + 1] == s[i] { j += 2; i += 1 }
                else if j < p.count && p[j] != "\\" && (p[j] == "?" || p[j] == s[i]) { j += 1; i += 1 }
                else if star >= 0 { end += 1; i = end; j = star + 1 }
                else { return false }
            }
            return p[j...].allSatisfy { $0 == "*" }
        }
        func contains(_ path: [String], folder isDirectory: Bool) -> Bool {
            var states: Set<Int> = [0]
            for (index, component) in path.enumerated() {
                if !anchored { states.insert(0) }
                var next = Set<Int>()
                for var j in states {
                    while j < names.count && names[j] == "**" {
                        next.insert(j)
                        j += 1
                    }
                    if j < names.count, matches(component, names[j]) { next.insert(j+1) }
                }
                let directory = isDirectory || index < path.count - 1
                if !folder || directory {
                    if next.contains(names.count) || next.contains(where: { names[$0...].allSatisfy { $0 == "**" } }) { return true }
                }
                states = next
                if anchored && states.isEmpty { return false }
            }
            return false
        }
    }
    private let patterns: [Pattern]
    private let included: [Pattern]
    init(_ settings: SyncSettings) {
        patterns = settings.exclusions.map(Pattern.init)
        included = (settings.inclusions ?? []).map(Pattern.init)
    }
    // Scanners skip metadata before opening it. Older saved paths bypass both scanners.
    func excludesSavedPath(_ path: String) -> Bool {
        BuiltInExclusions.containsMetadata(path) || excludes(path, false)
    }

    func excludes(_ path: String, _ directory: Bool) -> Bool {
        if patterns.isEmpty && (directory || included.isEmpty) { return false }
        let parts = foldName(path).split(separator: "/").map(String.init)
        // Never prune a parent just because only a descendant was requested.
        if patterns.contains(where: { $0.contains(parts, folder: directory) }) { return true }
        return !directory && !included.isEmpty && !included.contains { $0.contains(parts, folder: false) }
    }
}

extension SyncSettings {
    func action(_ original: Action, left: Bool, right: Bool) -> Action? {
        let rule: CustomRule
        switch mode {
        case .twoWay: return original
        case .mirror: rule = reverse ? .right : .left
        case .update:
            guard reverse ? right : left else { return nil }
            rule = reverse ? .right : .left
        case .custom: rule = left ? (right ? different : leftOnly) : rightOnly
        }
        switch rule {
        case .left: return left ? .upload : .deleteRemote
        case .right: return right ? .download : .deleteLocal
        case .ask: return .conflict
        case .skip: return nil
        }
    }
}

// Coalesce a creation and deletion only if they refer unambiguously to a
// single unchanged file that was previously agreed on. Never pair by name
// or size alone. The pair is now one indivisible selection in the preview.
func coalesceMoves(_ changes: [Change], baseline: [String:String], left: [String:Stamp],
                   right: [String:Stamp], driveTokens: [String:String]?, isDrive: Bool) -> [Change] {
    guard !baseline.isEmpty, changes.count >= 2 else { return changes }
    let counts = baseline.values.reduce(into: [String:Int]()) { $0[$1, default:0] += 1 }
    let ls = left.values.reduce(into: [String:Int]()) { $0[$1.digest, default:0] += 1 }
    let rs = right.values.reduce(into: [String:Int]()) { $0[$1.digest, default:0] += 1 }
    var candidates = [String:Change]()
    for c in changes where c.action == .deleteLocal || c.action == .deleteRemote {
        guard let hash = baseline[c.path], (c.local ?? c.remote)?.digest == hash,
              counts[hash] == 1, ls[hash] == 1, rs[hash] == 1 else { continue }
        candidates[hash] = c
    }
    var paired = Set<String>()
    let result: [Change] = changes.map { c in
        guard baseline[c.path] == nil, let source = c.local ?? c.remote,
              let old = candidates[source.digest], let previous = old.local ?? old.remote,
              source.size == previous.size else { return c }
        switch (old.action,c.action) {
        case (.deleteRemote,.upload) where c.remote == nil,
             (.deleteLocal,.download) where c.local == nil: break
        default: return c
        }
        if isDrive {
            guard let id = driveTokens?[old.path]?.split(separator:":").first,
                  (c.remote ?? old.remote)?.token.split(separator:":").first == id else { return c }
        }
        var move = c
        move.moveFrom = old.path
        move.moved = previous
        paired.insert(old.path)
        return move
    }
    return result.filter { !paired.contains($0.path) }
}

// Count payload once, including Drive originals retrieved for recovery.
// Resumed bytes contribute to the file position, never to this run's rate.
final class TransferMeter {
    private let report: (TransferStats) -> Void
    private var value = TransferStats()
    private struct FileProgress {
        let path: String
        let phase: String
        let size: Int64
        var position: Int64 = 0
    }
    private let lock = NSLock()
    private var files = [Int: FileProgress]()
    private var focus = 0
    private var started: TimeInterval?
    private var active: TimeInterval = 0
    private let now: () -> TimeInterval
    init(total: Int64, report: @escaping (TransferStats) -> Void,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.report = report
        self.now = now
        value.total = total
    }
    // Count overlapping transfers once in elapsed time. A resumed prefix
    // reduces the network total exactly once for its own file.
    func begin(_ path: String, _ phase: String, _ size: Int64, lane: Int = 0) {
        lock.withLock {
            if files.isEmpty { started = now() }
            let file = FileProgress(path: path, phase: phase, size: size)
            files[lane] = file
            publish(lane)
        }
    }
    func add(_ bytes: Int64) {
        lock.withLock {
            guard let file = files[0] else { return }
            advance(0, file.position + bytes, bytes)
        }
    }
    func block(_ position: Int64, _ delta: Int64, lane: Int = 0) {
        lock.withLock { advance(lane, position, delta) }
    }
    private func advance(_ lane: Int, _ position: Int64, _ delta: Int64) {
        guard var file = files[lane], position >= file.position, position <= file.size,
              delta >= 0, delta <= position - file.position else { return }
        value.total -= position - file.position - delta
        value.transferred += delta
        file.position = position
        files[lane] = file
        publish(lane)
    }
    private func publish(_ lane: Int) {
        // Keep one file visible until it finishes instead of switching on
        // every block arriving from another simultaneous transfer.
        if files[focus] == nil { focus = lane }
        guard let file = files[focus] else { return }
        value.activeFiles = files.count
        value.file = file.path
        value.phase = file.phase
        value.fileTotal = file.size
        value.fileBytes = file.position
        let interval = active + (started.map { max(0, now() - $0) } ?? 0)
        value.bytesPerSecond = interval > 0 ? Double(value.transferred)/interval : 0
        value.remainingSeconds = value.bytesPerSecond > 0 ? Double(value.total-value.transferred)/value.bytesPerSecond : nil
        report(value)
    }
    func end(lane: Int = 0) {
        lock.withLock {
            guard let file = files[lane] else { return }
            if file.position < file.size { advance(lane, file.size, file.size - file.position) }
            files[lane] = nil
            if let next = files.keys.min() {
                if focus == lane { focus = next }
                publish(next)
            } else if let started {
                value.activeFiles = 0
                active += max(0, now() - started)
                self.started = nil
            }
        }
    }
    func finished(warning: String? = nil) {
        value.phase = "Verified"
        value.warning = warning
        value.remainingSeconds = 0
        report(value)
    }
}
