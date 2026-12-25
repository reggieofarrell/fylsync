import Foundation
import CryptoKit

struct FylSyncError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
func sha256(_ data: Data) -> String { hexDigest(SHA256.hash(data: data)) }
func hexDigest<S: Sequence>(_ digest: S) -> String where S.Element == UInt8 {
    let digits = Array("0123456789abcdef".utf8)
    return String(decoding: digest.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
}
func ignoreName(_ name: String) -> Bool {
    let n = name.lowercased()
    return [".ds_store", ".localized", "_gsdata_", ".spotlight-v100", ".trashes", ".fseventsd", "icon\r"].contains(n) ||
        n.hasPrefix("._") || n.hasPrefix(".fylsync-tmp-") ||
        [".ffs_db", ".ffs_lock", ".ffs_tmp"].contains(where: n.hasSuffix)
}
func validatePath(_ path: String) throws {
    guard path.utf8.count <= 3000 else { throw FylSyncError("Path is too long. Choose a more specific project folder.") }
    for s in path.split(separator: "/", omittingEmptySubsequences: false) {
        guard !s.isEmpty, s != ".", s != "..", s.utf8.count <= 255, !s.utf8.contains(47), !s.utf8.contains(58),
              !s.utf8.contains(92), !s.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !ignoreName(String(s)) else { throw FylSyncError("Unsupported or unsafe path: \(path.debugDescription)") }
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
struct Plan {
    let job: Job
    let changes: [Change]
    let local: [String: Stamp]
    let remote: [String: Stamp]
    let token: String
    let initial: Bool
    var interrupted: Bool = false
    var skipped: Set<String> = []
    var ignoredCount = 0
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

struct SyncSettings: Codable, Equatable {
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
                  !rule.contains("\\"), !rule.contains("["), !rule.contains("]"),
                  rule.rangeOfCharacter(from: .controlCharacters) == nil,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && (!$0.contains("**") || $0 == "**") }) else {
                throw FylSyncError("Invalid filter “\(rule)”. Use * or ? within names, ** between folders and / for paths.")
            }
        }
    }
}
extension Job {
    enum CodingKeys: String, CodingKey { case id, name, local, remote, isDrive, settings, driveAccountID }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        local = try c.decode(String.self, forKey: .local)
        remote = try c.decode(String.self, forKey: .remote)
        isDrive = try c.decode(Bool.self, forKey: .isDrive)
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
