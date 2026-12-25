// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct FilterDraft {
    enum Match: String, CaseIterable {
        case path = "Selected paths", name = "Names anywhere", type = "File extensions"
    }
    enum Target { case include, exclude }

    var include: String
    var exclude: String
    var analysisFiles: Bool
    var backups: Bool

    init(_ settings: SyncSettings) {
        include = (settings.inclusions ?? []).joined(separator: "\n")
        analysisFiles = settings.exclusions.contains("*.asd")
        backups = settings.exclusions.contains("Backup/")
        exclude = settings.exclusions.filter { $0 != "*.asd" && $0 != "Backup/" }.joined(separator: "\n")
    }

    private func lines(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func apply(to settings: inout SyncSettings) {
        let included = lines(include)
        settings.inclusions = included.isEmpty ? nil : included
        settings.exclusions = []
        if analysisFiles { settings.exclusions.append("*.asd") }
        if backups { settings.exclusions.append("Backup/") }
        for line in lines(exclude) where !settings.exclusions.contains(line) {
            settings.exclusions.append(line)
        }
    }

    static func root(for job: Job, right: Bool) throws -> URL {
        let path = try safeRoot(right && !job.isDrive ? job.remote : job.local)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else {
            throw FylSyncError("Reconnect the folder before choosing files.")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func pattern(_ url: URL, in root: URL, match: Match) throws -> String {
        // Use the same canonical path and symlink checks as the sync engine.
        guard url.isFileURL else { throw FylSyncError("Choose a local file or folder.") }
        let path = try safeRoot(url.path)
        let parts = URL(fileURLWithPath: path).pathComponents
        let base = root.pathComponents
        guard parts.count > base.count, parts.starts(with: base), let name = parts.last else {
            throw FylSyncError("Choose items inside \(root.path), without selecting the entire folder.")
        }
        let relative = parts.dropFirst(base.count).joined(separator: "/")
        if let protected = parts.dropFirst(base.count).first(where: ignoreName) {
            throw FylSyncError("“\(protected)” is reserved by FylSync. See Built-in exclusions in Filters.")
        }
        try validatePath(relative)
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isAliasFileKey])
        let folder = info.isDirectory == true
        guard folder || (info.isRegularFile == true && info.isAliasFile != true) else {
            throw FylSyncError("Choose regular files or folders. Aliases and special files aren’t supported.")
        }
        let rule: String
        switch match {
        case .path: rule = "/" + FilterSyntax.literal(relative) + (folder ? "/" : "")
        case .name: rule = FilterSyntax.literal(name) + (folder ? "/" : "")
        case .type:
            guard !folder, !url.pathExtension.isEmpty else {
                throw FylSyncError("Choose files with extensions, or use Selected paths instead.")
            }
            rule = "*." + FilterSyntax.literal(url.pathExtension)
        }
        guard rule.trimmingCharacters(in: .whitespacesAndNewlines) == rule,
              !rule.contains(where: { $0.isNewline }) else {
            throw FylSyncError("This name contains whitespace the filter editor can’t preserve.")
        }
        return rule
    }

    // Validate the entire selection before changing either editor. Preserve handwritten text.
    @discardableResult
    mutating func add(_ urls: [URL], in root: URL, match: Match, to target: Target) throws -> Int {
        var settings = SyncSettings()
        apply(to: &settings)
        var seen = Set((target == .include ? settings.inclusions ?? [] : settings.exclusions).map(foldName))
        var additions = [String]()
        for url in urls {
            let rule = try Self.pattern(url, in: root, match: match)
            if seen.insert(foldName(rule)).inserted { additions.append(rule) }
        }
        guard !additions.isEmpty else { return 0 }
        let field = target == .include ? \Self.include : \Self.exclude
        var candidate = self
        let current = self[keyPath: field]
        let separator = current.isEmpty || current.last?.isNewline == true ? "" : "\n"
        candidate[keyPath: field] += separator + additions.joined(separator: "\n")
        candidate.apply(to: &settings)
        try settings.validate()
        self = candidate
        return additions.count
    }
}
