// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// A scan owns its inventory. The two workers never mutate a common collection.
final class ScanInventory {
    let side: ScanIssue.Side
    let metadataOnly: Bool
    var meter: ScanMeter?
    var cached = [String:Stamp]()
    var entries = [String:DiskEntry]()
    // These files have already been read and hashed during local enumeration.
    var inspected = [String:Stamp]()
    var order = [String]()
    private(set) var files = Set<String>()
    private(set) var directories = Set<String>()
    // An include rule can hide a file that blocks a matching descendant
    // on the other side. Keep its name for file/folder checks only.
    private(set) var filteredFiles = Set<String>()
    func filteredFile(_ path: String) { filteredFiles.insert(path) }
    private(set) var issues = Set<ScanIssue>()
    private let progress: Report

    init(_ side: ScanIssue.Side, metadataOnly: Bool, progress: @escaping Report) {
        self.side = side
        self.metadataOnly = metadataOnly
        self.progress = progress
    }

    func record(_ path: String, directory: Bool) {
        if directory { directories.insert(path) } else { files.insert(path) }
        let count = files.count + directories.count
        if metadataOnly && count % 250 == 0 {
            progress("Inspected \(count) items in this folder…", 0, 0)
        }
    }

    func skip(_ path: String, _ reason: String, autorunWarning: Bool = false) {
        issues.insert(ScanIssue(side: side, path: path, reason: reason, autorunWarning: autorunWarning))
    }
}

// Cover spelling variants recognized by either comparison layer. Always check
// whole components, so a protected "Mix" never hides its sibling "Mixes".
private func comparisonKey(_ path: String) -> String {
    path.components(separatedBy: "/").map {
        foldName($0.trimmingCharacters(in: .whitespacesAndNewlines)).uppercased()
    }.joined(separator: "/")
}

struct ProtectedPaths {
    private var roots = Set<String>()
    private var ancestors = Set<String>()

    init(_ issues: [ScanIssue]) {
        for issue in issues {
            var key = comparisonKey(issue.path)
            roots.insert(key)
            while let index = key.lastIndex(of: "/") {
                key.removeSubrange(index...)
                ancestors.insert(key)
            }
        }
    }

    // File operations must also avoid replacing the parent of a skipped item.
    func contains(_ path: String) -> Bool {
        guard !roots.isEmpty else { return false }
        var key = comparisonKey(path)
        if ancestors.contains(key) { return true }
        while true {
            if roots.contains(key) { return true }
            guard let index = key.lastIndex(of: "/") else { return false }
            key.removeSubrange(index...)
        }
    }
}

struct CompatibilityReport {
    let leftCount: Int
    let rightCount: Int
    let issues: [ScanIssue]
    let metadataOnly: Bool

    init(leftCount: Int, rightCount: Int, issues: [ScanIssue], metadataOnly: Bool) {
        self.leftCount = leftCount
        self.rightCount = rightCount
        self.issues = issues
        self.metadataOnly = metadataOnly
    }

    init(_ left: ScanInventory, _ right: ScanInventory, history: [String:String], fastHistory: [String:FastMatch] = [:]) {
        // Include empty folders and ancestors from saved history. A file vs
        // directory conflict can otherwise look like several unrelated deletes.
        var issues = left.issues.union(right.issues)
        var entries = [String:(path: String, directory: Bool)]()
        var conflicts = [String:Set<String>]()
        var mixedTypes = Set<String>()
        func register(_ path: String, directory: Bool) {
            let key = comparisonKey(path)
            if let prior = entries[key] {
                if prior.directory != directory || prior.path != path {
                    if prior.directory != directory { mixedTypes.insert(key) }
                    conflicts[key, default: []].insert(prior.path)
                    conflicts[key, default: []].insert(path)
                }
            } else { entries[key] = (path, directory) }
        }
        for scan in [left, right] {
            for file in scan.files { register(file, directory: false) }
            for folder in scan.directories { register(folder, directory: true) }
        }
        var parents = Set<String>()
        func registerHistory(_ path: String) {
            register(path, directory: false)
            var parent = path
            while let index = parent.lastIndex(of: "/") {
                parent.removeSubrange(index...)
                if !parents.insert(parent).inserted { break }
                register(parent, directory: true)
            }
        }
        history.keys.forEach(registerHistory)
        fastHistory.keys.forEach(registerHistory)
        for scan in [left, right] {
            for path in scan.filteredFiles {
                let key = comparisonKey(path)
                if entries[key]?.directory == true || mixedTypes.contains(key) {
                    register(path, directory: false)
                }
            }
        }
        for (key, paths) in conflicts {
            let reason = mixedTypes.contains(key) ? "A file and folder share this location."
                : "Names differ only in case, spacing or Unicode spelling."
            for path in paths { issues.insert(ScanIssue(side: .both, path: path, reason: reason)) }
        }
        let ordered = issues.sorted {
            if $0.autorunWarning != $1.autorunWarning { return $0.autorunWarning }
            return ($0.path, $0.side.rawValue, $0.reason) < ($1.path, $1.side.rawValue, $1.reason)
        }
        let protected = ProtectedPaths(ordered)
        self.init(leftCount: left.files.lazy.filter { !protected.contains($0) }.count,
                  rightCount: right.files.lazy.filter { !protected.contains($0) }.count,
                  issues: ordered, metadataOnly: left.metadataOnly)
    }
}
