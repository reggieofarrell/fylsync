// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum FolderSection: String, CaseIterable {
    case home = "My Drive", shared = "Shared with me", starred = "Starred"
    var symbol: String {
        switch self {
        case .home: return "externaldrive"
        case .shared: return "person.2"
        case .starred: return "star"
        }
    }
}

struct DriveChoice: Equatable, Identifiable {
    let id: String
    let name: String
    var key: String?
    var canCreate = false
    var modified: String?
    var owner: String?
    var link: String {
        "https://drive.google.com/drive/folders/" + id + (key.map { "?resourcekey=" + $0 } ?? "")
    }
}

struct FolderLocation: Equatable {
    var section: FolderSection = .home
    var trail = [DriveChoice]()
    var search = ""
    var current: DriveChoice? { trail.last }
    var title: String { current?.name ?? (search.isEmpty ? section.rawValue : "Search results") }
    var canCreate: Bool { current?.canCreate ?? (section == .home && search.isEmpty) }
}

struct FolderPage {
    var items: [DriveChoice]
    var more: String?
    var parent: DriveChoice?
}

protocol FolderBrowsing: AnyObject {
    func list(_ location: FolderLocation, page: String?) throws -> FolderPage
    func resolve(_ link: String) throws -> DriveChoice
    func create(_ name: String, in location: FolderLocation) throws -> DriveChoice
}

enum FolderProblem: LocalizedError {
    case missing, trashed, denied, invalid, changed, duplicate, uncertain
    var errorDescription: String? {
        switch self {
        case .missing: return "Folder unavailable. It may have been deleted or unshared. Check the link and account."
        case .trashed: return "This folder is in Drive Trash. Restore it in Drive before syncing."
        case .denied: return "Drive denied access. Check sharing, account permissions and quota."
        case .invalid: return "Choose a project folder inside Drive. Files, shortcuts and drive roots cannot be paired."
        case .changed: return "The folder changed. Refresh and check the destination again."
        case .duplicate: return "That name is already in use. Choose another name."
        case .uncertain: return "Couldn’t verify the new folder. Refresh and check Drive before trying again."
        }
    }
}

func newDriveFolderName(_ value: String) throws -> String {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.contains("/"), (try? validatePath(name)) != nil else {
        throw FylSyncError("Enter a valid folder name without slashes or colons.")
    }
    return name
}

func driveLiteral(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
}

func driveFolderURL(_ value: String) -> URL? {
    guard let folder = try? DriveFolder(value) else { return nil }
    return URL(string: folder.link)
}
