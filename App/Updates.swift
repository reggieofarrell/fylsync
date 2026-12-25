// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct FylSyncRelease: Decodable, Equatable {
    struct Asset: Decodable, Equatable {
        let name: String
        let browser_download_url: String
    }
    let tag_name: String
    let prerelease: Bool
    let draft: Bool
    let assets: [Asset]

    static let endpoint = URL(string: "https://api.github.com/repos/reggieofarrell/fylsync/releases/latest")!
    static let releases = "https://github.com/reggieofarrell/fylsync/releases"
    private static func components(_ value: String) -> [Int]? {
        let parts = value.components(separatedBy: ".")
        let numbers = parts.compactMap(Int.init)
        guard parts.count == 3, numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init) == parts else { return nil }
        return numbers
    }
    func newer(than installed: String) throws -> String? {
        let version = String(tag_name.dropFirst())
        let file = "FylSync-" + version + ".dmg"
        guard !prerelease, !draft, tag_name.first == "v",
              let remote = Self.components(version), let current = Self.components(installed),
              assets.contains(where: {
                  $0.name == file && $0.browser_download_url == Self.releases + "/download/" + tag_name + "/" + file
              }) else { throw URLError(.cannotParseResponse) }
        return current.lexicographicallyPrecedes(remote) ? version : nil
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func latest() async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, timeoutInterval: 12)
        request.setValue("FylSync-Update-Check", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard response.url == endpoint, (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 2_000_000 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let page: URL?
    }
    @Published var notice: Notice?
    @Published private(set) var checking = false
    @Published var automatic: Bool {
        didSet { defaults.set(automatic, forKey: "automaticUpdates") }
    }
    private let defaults: UserDefaults
    private let installed: String
    private let fetch: () async throws -> FylSyncRelease

    init(defaults: UserDefaults = .standard,
         installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         fetch: @escaping () async throws -> FylSyncRelease = FylSyncRelease.latest) {
        self.defaults = defaults
        self.installed = installed
        self.fetch = fetch
        automatic = defaults.object(forKey: "automaticUpdates") as? Bool ?? true
    }

    func check(manual: Bool = false, now: Date = Date(), canPresent: () -> Bool = { true }) async {
        guard !checking, notice == nil else { return }
        if !manual {
            guard automatic else { return }
            if let last = defaults.object(forKey: "lastUpdateCheck") as? Date,
               (0..<86400).contains(now.timeIntervalSince(last)) { return }
        }
        checking = true
        defer { checking = false }
        do {
            let release = try await fetch()
            let newer = try release.newer(than: installed)
            guard !Task.isCancelled, manual || automatic else { return }
            if let newer, manual || defaults.string(forKey: "shownRelease") != newer {
                guard canPresent() else { return }
                notice = Notice(title: "FylSync " + newer + " is available",
                                detail: "You have " + installed + ". Review the release notes and download the disk image on GitHub.",
                                page: URL(string: FylSyncRelease.releases + "/tag/v" + newer))
                defaults.set(newer, forKey: "shownRelease")
            } else if manual {
                notice = Notice(title: "FylSync is up to date", detail: "Installed version " + installed, page: nil)
            }
            defaults.set(now, forKey: "lastUpdateCheck")
        } catch {
            guard !Task.isCancelled else { return }
            defaults.set(now, forKey: "lastUpdateCheck")
            if manual {
                notice = Notice(title: "Couldn’t check for updates",
                                detail: "Try again later or check the releases on GitHub.",
                                page: URL(string: FylSyncRelease.releases))
            }
        }
    }
}
