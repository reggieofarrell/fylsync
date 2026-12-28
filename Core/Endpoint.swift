import Foundation
import CryptoKit

struct FylSyncError: LocalizedError {
    let message: String
    let itemOnly: Bool
    init(_ message: String, itemOnly: Bool = false) { self.message = message; self.itemOnly = itemOnly }
    var errorDescription: String? { message }
}
func sha256(_ data: Data) -> String { hexDigest(SHA256.hash(data: data)) }
func hexDigest<S: Sequence>(_ digest: S) -> String where S.Element == UInt8 {
    let digits = Array("0123456789abcdef".utf8)
    return String(decoding: digest.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
}
// The UI lists the same single-name rules that both scanners check before descending.
// Only leading or trailing stars are needed here, independent of user glob settings.
enum BuiltInExclusions {
    struct Rules {
        let patterns: [String]
        private let exact: Set<String>
        private let prefixes, suffixes: [String]

        init(_ patterns: [String]) {
            self.patterns = patterns
            let names = patterns.map { $0.lowercased() }
            exact = Set(names.filter { !$0.contains("*") })
            prefixes = names.filter { $0.hasSuffix("*") }.map { String($0.dropLast()) }
            suffixes = names.filter { $0.hasPrefix("*") }.map { String($0.dropFirst()) }
        }

        func matches(_ lowercased: String) -> Bool {
            exact.contains(lowercased) || prefixes.contains(where: lowercased.hasPrefix)
                || suffixes.contains(where: lowercased.hasSuffix)
        }
    }

    static let finder = Rules([".DS_Store", ".localized", ".Spotlight-V100", ".Trashes", ".fseventsd", "Icon\r", "._*"])
    static let metadata = Rules([".DocumentRevisions-V100*", ".TemporaryItems", ".Trash", ".VolumeIcon.icns",
                                 ".com.apple.timemachine.*", ".AppleDouble", ".AppleDB", ".AppleDesktop"])
    static let windows = Rules(["RECYCLER", "RECYCLED", "$RECYCLE.BIN", "System Volume Information",
                                "Thumbs.db", "ehthumbs.db", "desktop.ini"])
    static let syncTools = Rules(["_gsdata_", "*.ffs_db", "*.ffs_lock", "*.ffs_tmp"])

    static func containsMetadata(_ path: String) -> Bool {
        path.split(separator: "/").contains {
            let name = $0.lowercased()
            return windows.matches(name) || metadata.matches(name)
        }
    }

    // Older recovery runs can contain names that have since become reserved.
    static func excludes(_ name: String, archived: Bool = false) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix(".fylsync-tmp-") || finder.matches(n) || syncTools.matches(n)
            || (!archived && (metadata.matches(n) || windows.matches(n)))
    }
}

func ignoreName(_ name: String) -> Bool {
    BuiltInExclusions.excludes(name)
}
// Keep POSIX paths as keys everywhere. Finder renders a colon within a Mac
// filename as a slash. Split off components BEFORE using this for display.
func finderPath(_ path: String) -> String {
    path.replacingOccurrences(of: ":", with: "/")
}

private func unsupportedCharacter(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar) ||
    (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
}

func validatePath(_ path: String, archived: Bool = false) throws {
    func problem(_ reason: String) -> FylSyncError {
        FylSyncError("\(reason) \(path.debugDescription)", itemOnly: true)
    }
    guard path.utf8.count <= 3000 else { throw problem("Path exceeds 3,000 UTF-8 bytes.") }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count <= 128 else { throw problem("Path exceeds 128 levels.") }
    for s in parts {
        guard !s.isEmpty, s != ".", s != "..", !s.utf8.contains(47) else {
            throw problem("Empty, relative or ambiguous path component.")
        }
        guard s.utf16.count <= 255 else { throw problem("A name exceeds 255 UTF-16 units.") }
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw problem("A name contains only whitespace.")
        }
        if let c = s.unicodeScalars.first(where: unsupportedCharacter) {
            throw problem(String(format: "Unsupported control character U+%04X.", c.value))
        }
        guard !BuiltInExclusions.excludes(String(s), archived: archived) else {
            throw problem("Reserved metadata or temporary filename.")
        }
    }
}
struct ScanIssue: Hashable {
    enum Side: String { case left, right, both }
    let side: Side
    let path: String
    let reason: String
    var autorunWarning = false

    var displayPath: String {
        let label = finderPath(path)
        guard label.unicodeScalars.contains(where: unsupportedCharacter) else { return label }
        return label.unicodeScalars.map {
            unsupportedCharacter($0) ? String(format: "‹U+%04X›", $0.value) : String($0)
        }.joined()
    }
}
struct Stamp: Codable, Equatable {
    let digest: String
    let size: Int64
    let token: String
}
protocol Endpoint: AnyObject {
    var identity: String { get }
    func scan() throws -> [String: Stamp]
    func capture(_ path: String, expected: Stamp, stage: URL, cache: URL) throws
    @discardableResult func install(_ source: StagedFile, to path: String, expected: Stamp?, cache: URL,
                                    recheck: () throws -> Void) throws -> Stamp
    func remove(_ path: String, expected: Stamp) throws
}

struct DriveLogin: Identifiable, Equatable {
    let id: String
    let email: String?
    var title: String {
        if let email, !email.isEmpty { return email }
        return "Google account · " + id.prefix(8)
    }
    static func valid(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static let unavailable = FylSyncError("This pair’s Google account is unavailable. Connect the original account before syncing.")
}

struct Job: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var local: String // absolute filesystem path
    var remote: String // absolute filesystem path or Drive URL / folder ID
    var isDrive: Bool
    var settings = SyncSettings()
    var driveAccountID: String? = nil // hash of Drive permissionId, never a token
    // Only whole-volume pairs store identities before their first successful sync.
    var volumePins: [String:String]? = nil
}
enum Action: String, Codable, CaseIterable {
    case upload, download, deleteLocal, deleteRemote, conflict
}
struct Change: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let action: Action
    let local: Stamp?
    let remote: Stamp?
    var moveFrom: String? = nil
    var moved: Stamp? = nil

    // Conflict preferences choose between two existing versions. Only a
    // deliberate review choice may propagate a deletion in a conflict.
    func resolution(in job: Job, overrides: [String:Resolution]) -> Resolution {
        if let choice = overrides[path] { return choice }
        guard action == .conflict, local != nil, remote != nil,
              job.settings.mode == .twoWay || job.settings.mode == .custom else { return .keepBoth }
        return job.settings.defaultConflictAction ?? .keepBoth
    }
}
// Fast agreements are metadata, never content digests or move candidates.
struct FastMatch: Equatable, Codable {
    let left: String
    let right: String
}

struct Plan {
    let job: Job
    let changes: [Change]
    let local: [String: Stamp]
    let remote: [String: Stamp]
    let token: String
    let initial: Bool
    var fastMatches: [String:FastMatch] = [:]
    var leftCount: Int { local.count + fastMatches.count }
    var rightCount: Int { remote.count + fastMatches.count }
    var interrupted: Bool = false
    var skipped: Set<String> = []
    var ignoredCount = 0
    var issues: [ScanIssue] = []
    var driveName: String? = nil
    var selectedChanges: [Change] { changes.filter { !skipped.contains($0.path) } }
}
enum Resolution: String, CaseIterable, Codable {
    case keepBoth, keepLocal, keepRemote
}
typealias Report = (_ message: String, _ completed: Int, _ total: Int) -> Void
typealias Cancelled = () -> Bool
// SyncService provides synchronous throwing functions to call on worker thread.
// static var home: URL (app support / FylSync)
// static func vault(for job: Job) -> URL
// static func compare(_ job: Job, progress: @escaping Report, cancelled: @escaping Cancelled) throws -> Plan
// static func apply(_ plan: Plan, resolutions: [String: Resolution], progress: @escaping Report, cancelled: @escaping Cancelled) throws -> URL  // run recovery folder
// total == 0 means indeterminate. No changes but initial == true: require Apply to establish baseline.
// When conflict has missing side keepBoth restores surviving file. keepLocal/keepRemote propagate deletion if that side is absent.

enum ComparisonMode: String, Codable, CaseIterable {
    case fast, cached, full
    var title: String {
        switch self {
        case .fast: return "Fast"
        case .cached: return "Cached checksums"
        case .full: return "Full content"
        }
    }
}

enum SyncMode: String, Codable, CaseIterable { case twoWay, mirror, update, custom }
enum CustomRule: String, Codable, CaseIterable { case left, right, skip, ask }
enum VaultMode: String, Codable, CaseIterable {
    case off, protect, full
    var title: String {
        switch self {
        case .off: return "Off"
        case .protect: return "Protect destructive changes"
        case .full: return "Full history"
        }
    }
}

struct VaultLocation: Codable, Equatable {
    let path: String
    let identity: String
}

// A backslash quotes filter symbols, including a literal backslash.
enum FilterSyntax {
    private static let symbols = "*?[]\\"

    static func literal(_ name: String) -> String {
        var result = ""
        for c in name {
            if symbols.contains(c) { result.append("\\") }
            result.append(c)
        }
        return result
    }

    static func validComponent(_ part: Substring) -> Bool {
        if part == "**" { return true }
        guard !part.isEmpty, part != ".", part != ".." else { return false }
        var chars = part.makeIterator()
        var star = false
        while let c = chars.next() {
            if c == "\\" {
                guard let quoted = chars.next(), symbols.contains(quoted) else { return false }
            } else if c == "[" || c == "]" || (star && c == "*") {
                return false
            }
            star = c == "*"
        }
        return true
    }
}

struct SyncSettings: Codable, Equatable {
    var comparison: ComparisonMode?
    var comparisonMode: ComparisonMode { comparison ?? .cached }
    var mode: SyncMode = .twoWay
    var reverse = false
    var exclusions: [String] = []
    var inclusions: [String]?
    var defaultConflictAction: Resolution? // Older pairs default to Keep both.
    var keepRuns: Int? = nil
    // Older pairs lack this key and retain their original full-history behavior.
    var vaultMode: VaultMode? = .protect
    var historyMode: VaultMode { vaultMode ?? .full }
    var vaultLocation: VaultLocation?
    var keepDays: Int?
    var maxVaultBytes: Int64?
    var hasLimits: Bool {
        historyMode != .off && (keepRuns != nil || keepDays != nil || maxVaultBytes != nil)
    }
    var leftOnly: CustomRule = .left
    var rightOnly: CustomRule = .right
    var different: CustomRule = .ask

    func validate() throws {
        guard keepDays.map({ (1...36500).contains($0) }) ?? true,
              maxVaultBytes.map({ $0 > 0 && $0 <= 1_000_000_000_000_000 }) ?? true else {
            throw FylSyncError("Choose a positive storage limit and an age between 1 and 36,500 days.")
        }
        if let location = vaultLocation {
            guard location.path.hasPrefix("/"), !location.path.contains("\0"), !location.identity.isEmpty else {
                throw FylSyncError("Choose a valid Version Vault folder.")
            }
        }
        guard keepRuns.map({ (1...1000).contains($0) }) ?? true else {
            throw FylSyncError("Choose between 1 and 1,000 verified runs or keep all.")
        }
        let rules = exclusions + (inclusions ?? [])
        guard rules.count <= 200 else { throw FylSyncError("Use 200 or fewer filter patterns in total.") }
        for rule in rules {
            guard !rule.isEmpty, rule != "/", rule != "//" else { throw FylSyncError("Enter a file or folder pattern.") }
            var rule = rule
            if rule.hasPrefix("/") { rule.removeFirst() }
            if rule.hasSuffix("/") { rule.removeLast() }
            let parts = rule.split(separator: "/", omittingEmptySubsequences: false)
            guard rule.utf8.count <= 512, parts.count <= 64,
                  !rule.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0) }),
                  parts.allSatisfy(FilterSyntax.validComponent) else {
                throw FylSyncError("Invalid filter “\(rule)”. Use * or ? within names, ** between folders and / for paths.")
            }
        }
    }
}
extension Job {
    var comparisonMode: ComparisonMode {
        isDrive && settings.comparisonMode == .fast ? .cached : settings.comparisonMode
    }
    enum CodingKeys: String, CodingKey { case id, name, local, remote, isDrive, settings, driveAccountID, volumePins }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        local = try c.decode(String.self, forKey: .local)
        remote = try c.decode(String.self, forKey: .remote)
        isDrive = try c.decode(Bool.self, forKey: .isDrive)
        volumePins = try c.decodeIfPresent([String:String].self, forKey: .volumePins)
        driveAccountID = try c.decodeIfPresent(String.self, forKey: .driveAccountID)
        if let id = driveAccountID, !isDrive || !DriveLogin.valid(id) { throw DriveLogin.unavailable }
        settings = try c.decodeIfPresent(SyncSettings.self, forKey: .settings) ?? SyncSettings(vaultMode: .full)
        try settings.validate()
    }
}

struct TransferStats: Equatable {
    var file = ""
    var activeFiles = 0
    var fileBytes: Int64 = 0
    var fileTotal: Int64 = 0
    var transferred: Int64 = 0
    var total: Int64 = 0
    var bytesPerSecond: Double = 0
    var remainingSeconds: Double?
    var phase = ""
    var warning: String?
}
