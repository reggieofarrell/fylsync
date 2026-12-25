// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

// Keep the imported client in memory for review. Only a successful Google
// sign-in can persist the credential. Never trust URLs from a downloaded file.
struct DesktopClientFile {
    let client: GoogleClient
    let projectID: String?

    static func read(_ url: URL) throws -> Self {
        struct Document: Decodable {
            struct Installed: Decodable {
                let client_id: String
                let client_secret: String
                let project_id: String?
            }
            let installed: Installed
        }
        let invalid = FylSyncError("Choose the JSON downloaded for a Google OAuth Desktop app. Web clients, service accounts and token files won’t work.")
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              !url.path.contains("\0") else { throw invalid }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw FylSyncError("Couldn’t open the Desktop app JSON. Download a local copy and choose it again.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size < 65536,
              let bytes = try? file.read(upToCount: 65536), bytes.count == info.st_size,
              let value = try? JSONDecoder().decode(Document.self, from: bytes).installed,
              value.client_id.range(of: #"\A[A-Za-z0-9_-]+\.apps\.googleusercontent\.com\z"#, options: .regularExpression) != nil,
              !value.client_secret.isEmpty,
              value.client_secret.utf8.allSatisfy({ (33...126).contains($0) }) else { throw invalid }

        // Some older downloads omit project_id. Fall back to the project
        // picker instead of constructing a console link from unchecked text.
        var project: String?
        if let id = value.project_id, id.range(of: #"\A[a-z][a-z0-9-]{4,28}[a-z0-9]\z"#, options: .regularExpression) != nil {
            project = id
        }
        return Self(client: GoogleClient(client_id: value.client_id, client_secret: value.client_secret), projectID: project)
    }

    var driveAPI: URL {
        var page = URLComponents(string: "https://console.cloud.google.com/apis/library/drive.googleapis.com")!
        if let projectID { page.queryItems = [URLQueryItem(name: "project", value: projectID)] }
        return page.url!
    }
}

// Navigation is separate from the browser and the Keychain. A JSON file
// describes a client, but cannot attest to its audience or API enablement.
enum PersonalSetup {
    static let onboarding = URL(string: "https://console.cloud.google.com/auth/overview/personal")!
    case create, choose, enable(DesktopClientFile), review(DesktopClientFile)

    var index: Int {
        switch self {
        case .create: return 0
        case .choose: return 1
        case .enable: return 2
        case .review: return 3
        }
    }

    var previous: Self {
        switch self {
        case .create, .choose: return .create
        case .enable: return .choose
        case .review(let file): return .enable(file)
        }
    }
}
