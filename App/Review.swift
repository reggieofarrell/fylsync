import Foundation

extension Job {
    var leftTitle: String { isDrive ? "This Mac" : "Left folder" }
    var rightTitle: String { isDrive ? "Google Drive" : "Right folder" }
}

extension SyncMode {
    var label: String {
        switch self {
        case .twoWay: return "Two-way"
        case .mirror: return "Mirror"
        case .update: return "Update"
        case .custom: return "Custom"
        }
    }

    var directional: Bool { self == .mirror || self == .update }
}

extension SyncSettings {
    var vaultLimits: String {
        var parts = [String]()
        if let keepRuns { parts.append(keepRuns == 1 ? "1 run" : "\(keepRuns) runs") }
        if let keepDays { parts.append(keepDays == 1 ? "1 day" : "\(keepDays) days") }
        if let maxVaultBytes { parts.append(fileSize(maxVaultBytes)) }
        return parts.joined(separator: " · ")
    }
    var arrow: String { mode.directional ? (reverse ? "arrow.left" : "arrow.right") : "arrow.left.arrow.right" }
    func summary(_ job: Job) -> String {
        guard mode.directional else { return mode == .twoWay ? "Two-way sync" : "Custom rules" }
        let target = reverse ? job.leftTitle : job.rightTitle
        return mode.label + " → " + target
    }
}

enum ChangeSelection {
    case all, none, only(Set<String>), include(Set<String>, Bool)
}

// A missing copy needs an explicit restore/delete decision. Preferring a
// version for two-sided edits must never propagate a deletion elsewhere.
enum ConflictGroup: CaseIterable {
    case both, localOnly, remoteOnly

    var choices: [Resolution] {
        switch self {
        case .both: return Resolution.allCases
        case .localOnly: return [.keepBoth, .keepRemote]
        case .remoteOnly: return [.keepBoth, .keepLocal]
        }
    }

    func title(_ job: Job) -> String {
        switch self {
        case .both: return "Different versions"
        case .localOnly: return job.isDrive ? "Only on this Mac" : "Only in left folder"
        case .remoteOnly: return job.isDrive ? "Only on Google Drive" : "Only in right folder"
        }
    }
}

struct ConflictBatch: Identifiable {
    let id = UUID()
    let job: Job
    let token: String
    let items: [Change]
    let allChecked: [Change]
    let original: [String:Resolution]

    init?(plan: Plan, visible: Set<String>, resolutions: [String:Resolution]) {
        allChecked = plan.changes.filter { $0.action == .conflict && !plan.skipped.contains($0.path) }
        guard !allChecked.isEmpty else { return nil }
        items = allChecked.filter { visible.contains($0.path) }
        job = plan.job
        token = plan.token
        original = resolutions
    }

    func edits(_ choices: [ConflictGroup:Resolution], includeHidden: Bool = false) -> [String:Resolution] {
        var edits = [String:Resolution]()
        for item in includeHidden ? allChecked : items {
            let group = item.conflictGroup
            guard let choice = choices[group], group.choices.contains(choice),
                  choice != item.resolution(in: job, overrides: original) else { continue }
            edits[item.path] = choice
        }
        return edits
    }
}

extension Change {
    var conflictGroup: ConflictGroup {
        if local == nil { return .remoteOnly }
        if remote == nil { return .localOnly }
        return .both
    }

    func effective(_ resolution: Resolution) -> Action {
        guard action == .conflict else { return action }
        switch resolution {
        case .keepBoth: return local == nil ? .download : .upload
        case .keepLocal: return local == nil ? .deleteRemote : .upload
        case .keepRemote: return remote == nil ? .deleteLocal : .download
        }
    }

    func choice(_ resolution: Resolution, job: Job) -> String {
        switch resolution {
        case .keepBoth: return local == nil || remote == nil ? "Restore file" : "Keep both"
        case .keepLocal: return local == nil ? (job.isDrive ? "Delete on Drive" : "Delete on right") : "Use \(job.leftTitle)"
        case .keepRemote: return remote == nil ? (job.isDrive ? "Delete on Mac" : "Delete on left") : "Use \(job.rightTitle)"
        }
    }

    func explanation(_ resolution: Resolution, job: Job) -> String {
        if let previous = moveFrom {
            return "Move “\(finderPath(previous))” to “\(finderPath(path))” on the \(action == .upload ? "right" : "left"). Select or skip both paths together."
        }
        if action == .conflict, resolution == .keepBoth, local != nil, remote != nil {
            return "Save the right version under a new name in both folders. Use the left version at the original path."
        }
        let left = job.isDrive ? "this Mac" : "the left folder"
        let right = job.isDrive ? "Google Drive" : "the right folder"
        switch effective(resolution) {
        case .deleteLocal: return "Delete this file from \(left)."
        case .deleteRemote: return "Delete this file from \(right)."
        case .upload: return remote == nil ? "Copy this file to \(right)." : "Replace the file on \(right) with the left version."
        case .download: return local == nil ? "Copy this file to \(left)." : "Replace the file on \(left) with the right version."
        case .conflict: return ""
        }
    }
}

extension Plan {
    var selectedCount: Int { changes.count - skipped.count }
    var canCommit: Bool { changes.isEmpty ? initial && (issues.isEmpty || leftCount > 0 || rightCount > 0) : selectedCount > 0 }
    var isPartial: Bool { !skipped.isEmpty || ignoredCount > 0 || !issues.isEmpty }
    var skippedSummary: String? { summary(includeIssues: true) }
    func summary(includeIssues: Bool) -> String? {
        var parts: [String] = []
        if !fastMatches.isEmpty { parts.append("\(fastMatches.count) matched by size and modification time only") }
        if includeIssues && !issues.isEmpty { parts.append("\(issues.count) compatibility \(issues.count == 1 ? "issue" : "issues")") }
        if !skipped.isEmpty { parts.append("\(skipped.count) unchecked") }
        if ignoredCount > 0 { parts.append("\(ignoredCount) skipped by sync rules") }
        if let includes = job.settings.inclusions, !includes.isEmpty { parts.append("\(includes.count) include patterns active") }
        if !job.settings.exclusions.isEmpty { parts.append("\(job.settings.exclusions.count) exclusion rules active") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    mutating func select(_ selection: ChangeSelection) {
        switch selection {
        case .all: skipped.removeAll()
        case .none: skipped = Set(changes.map(\.path))
        case .only(let visible): skipped = Set(changes.lazy.map(\.path).filter { !visible.contains($0) })
        case .include(let paths, true): skipped.subtract(paths)
        case .include(let paths, false):
            if let path = paths.first, paths.count == 1 {
                if changes.contains(where: { $0.path == path }) { skipped.insert(path) }
            } else { skipped.formUnion(paths.intersection(changes.map(\.path))) }
        }
    }

    var interruptionNotice: String? {
        guard interrupted else { return nil }
        return "FylSync couldn’t verify the last sync. Files may already have changed. Check both folders and recovery copies in the version vault."
    }
}

struct ReviewConsent {
    var reviewedRecovery = false
    var reviewedReplacements = false
    var reviewedRetention = false

    func permits(_ plan: Plan, counts: ReviewCounts) -> Bool {
        (!plan.interrupted || reviewedRecovery)
            && (!plan.job.settings.hasLimits || reviewedRetention)
            && (!counts.needsConfirmation || reviewedReplacements)
    }
}

func fileSize(_ size: Int64) -> String {
    guard size >= 0 else { return "Unknown" }
    if size == 0 { return "0 bytes" }
    return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
}

// Sum destination file sizes, independent of how much must cross the network.
// A plan with several individually valid 64-bit sizes can exceed Int64.max.
struct WriteSize {
    private(set) var bytes: Int64? = 0
    var label: String { bytes.map(fileSize) ?? "Unknown" }

    mutating func include(_ version: Stamp?) {
        guard let count = bytes, let version, version.size >= 0 else {
            bytes = nil
            return
        }
        let (sum, overflow) = count.addingReportingOverflow(version.size)
        bytes = overflow ? nil : sum
    }
}

enum ReviewFilter: String, CaseIterable {
    case all = "All", leftOnly = "Left only", rightOnly = "Right only", conflict = "Conflicts", overwrite = "Replacements", delete = "Deletions", move = "Moves"

    func includes(_ change: Change, resolution: Resolution) -> Bool {
        let action = change.effective(resolution)
        switch self {
        case .all: return true
        case .leftOnly: return change.moveFrom == nil && change.local != nil && change.remote == nil
        case .rightOnly: return change.moveFrom == nil && change.remote != nil && change.local == nil
        case .conflict: return change.action == .conflict
        case .move: return change.moveFrom != nil
        case .overwrite: return change.moveFrom == nil && ((action == .upload && change.remote != nil) || (action == .download && change.local != nil))
        case .delete: return action == .deleteLocal || action == .deleteRemote
        }
    }
}

struct ReviewCounts {
    var leftSize = WriteSize(), rightSize = WriteSize()
    var leftOnly = 0, rightOnly = 0
    var toLeft = 0, toRight = 0
    var deleteLeft = 0, deleteRight = 0
    var replaceLeft = 0, replaceRight = 0
    var conflicts = 0, keepBoth = 0
    var moveLeft = 0, moveRight = 0, selected = 0
    var moves: Int { moveLeft + moveRight }
    var deletes: Int { deleteLeft + deleteRight }
    var replaces: Int { replaceLeft + replaceRight }
    var needsConfirmation: Bool { deletes > 0 || replaces > 0 }

    init(_ plan: Plan, _ resolutions: [String: Resolution], includeUnchecked: Bool = false) {
        for item in plan.changes where includeUnchecked || !plan.skipped.contains(item.path) {
            selected += 1
            if item.moveFrom != nil {
                if item.action == .upload { moveRight += 1 } else { moveLeft += 1 }
                continue
            }
            if item.local != nil && item.remote == nil { leftOnly += 1 }
            if item.remote != nil && item.local == nil { rightOnly += 1 }
            let choice = item.resolution(in: plan.job, overrides: resolutions)
            if item.action == .conflict {
                conflicts += 1
                if choice == .keepBoth, item.local != nil, item.remote != nil {
                    keepBoth += 1
                    leftSize.include(item.remote)
                    rightSize.include(item.remote)
                }
            }
            switch item.effective(choice) {
            case .upload:
                rightSize.include(item.local)
                toRight += 1
                if item.remote != nil { replaceRight += 1 }
            case .download:
                leftSize.include(item.remote)
                toLeft += 1
                if item.local != nil { replaceLeft += 1 }
            case .deleteLocal: deleteLeft += 1
            case .deleteRemote: deleteRight += 1
            case .conflict: break
            }
        }
    }

    func warning(_ plan: Plan) -> String? {
        var messages = [String]()
        if plan.leftCount == 0 { messages.append("The left folder has no tracked files.") }
        if plan.rightCount == 0 { messages.append("The right folder has no tracked files.") }
        if plan.job.isDrive && deleteLeft > 0 {
            messages.append("A change in Google Drive permissions can look like a deletion. Confirm that the missing files were intentionally removed.")
        }
        if deletes > 0 && (deletes >= 10 || deleteLeft > (max(plan.leftCount, 1) - 1) / 4 ||
                           deleteRight > (max(plan.rightCount, 1) - 1) / 4) {
            messages.append("This removes a large number or share of files. Check both locations before syncing.")
        }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
    }
}

enum DemoLibrary {
    static let studio = Job(name: "Studio projects", local: "/Users/Studio/Music/Shared Projects",
                            remote: "Shared Projects", isDrive: true)
    static let jobs = [studio, Job(name: "Sample library", local: "/Users/Studio/Music/Samples",
                                  remote: "/Volumes/Studio SSD/Samples", isDrive: false),
                       Job(name: "Recordings", local: "/Users/Studio/Music/Sets",
                           remote: "Recordings", isDrive: true)]
    static func plan(for job: Job) -> Plan {
        var local = [String: Stamp](), remote = [String: Stamp]()
        func stamp(_ size: Int64, _ value: String) -> Stamp {
            Stamp(digest: value, size: size, token: "")
        }
        let entries: [(String, Action, Int64?, Int64?)] = [
            ("Afterglow Project/Afterglow.als", .conflict, 1523100, 1335500),
            ("Afterglow Project/Samples/Recorded/Rhodes 01.wav", .upload, 37862000, nil),
            ("Blue Hour Project/Blue Hour.als", .download, 895011, 1085211),
            ("Blue Hour Project/Samples/Processed/Freeze/Vocals.wav", .download, nil, 89316423),
            ("Drift Project/Drift.als", .upload, 2204087, 2184200),
            ("Drift Project/Samples/Imported/Kick Tape.wav", .upload, 671332, nil),
            ("Night Train Project/Backup/Night Train v1.als", .deleteRemote, nil, 633987),
            ("Night Train Project/Samples/Recorded/Synth 02.aif", .download, nil, 33600002),
            ("Night Train Project/Samples/Recorded/Synth 03.aif", .download, nil, 32000002),
            ("Salt Project/Salt.als", .upload, 949032, nil),
            ("Salt Project/Samples/Imported/Hats.wav", .upload, 467815, nil),
            ("Salt Project/Samples/Imported/Clap.wav", .upload, 457822, nil)
        ]
        var changes = entries.map { path, action, l, r in
            local[path] = l.map { stamp($0, "A") }
            remote[path] = r.map { stamp($0, "B") }
            return Change(path: path, action: action, local: local[path], remote: remote[path])
        }
        let old = "Blue Hour Project/Samples/Imports/Room.wav"
        let new = "Blue Hour Project/Samples/Imported/Room.wav"
        let moved = stamp(7800003, "D")
        local[new] = moved
        remote[old] = moved
        changes.insert(Change(path: new, action: .upload, local: moved, remote: nil,
                              moveFrom: old, moved: moved), at: 3)
        for index in 0..<1783 {
            let key = "Samples/Archive/\(index).wav"
            local[key] = stamp(3456000, "C")
            remote[key] = local[key]
        }
        return Plan(job: job, changes: changes, local: local, remote: remote, token: "", initial: false)
    }
}

extension TransferStats {
    var rateLabel: String {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 1, bytesPerSecond < Double(Int64.max) else { return "—" }
        return fileSize(Int64(bytesPerSecond)) + "/s"
    }
    var remainingLabel: String {
        guard let seconds = remainingSeconds, seconds.isFinite, seconds >= 0 else { return "Estimating…" }
        if seconds > 86_400 * 365 { return "Over a year" }
        let n = Int(seconds.rounded(.up))
        if n < 60 { return "\(n)s" }
        if n < 3600 { return "\(n / 60)m \(n % 60)s" }
        if n < 86_400 { return "\(n / 3600)h \((n / 60) % 60)m" }
        return "\(n / 86_400)d \((n / 3600) % 24)h"
    }
}
