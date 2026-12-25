// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftUI

// One authenticated session per editor. Requests never overlap, and stale
// results cannot replace a newer selection or an edited URL.
private final class FolderSession: @unchecked Sendable {
    private let lock = NSLock()
    private var revision = 0
    private var active = 0
    private var browser: FolderBrowsing?
    let factory: (@escaping Cancelled) throws -> FolderBrowsing
    init(_ factory: @escaping (@escaping Cancelled) throws -> FolderBrowsing) { self.factory = factory }
    func next() -> Int { lock.withLock { revision += 1; return revision } }
    func current(_ id: Int) -> Bool { lock.withLock { id == revision } }
    // Only called from the browser's serial queue.
    func start(_ id: Int) throws -> FolderBrowsing {
        active = id
        if let browser { return browser }
        let value = try factory { [weak self] in
            guard let self else { return true }
            return !self.current(self.active)
        }
        browser = value
        return value
    }
}

@MainActor
final class FolderBrowser: ObservableObject {
    @Published private(set) var location = FolderLocation()
    @Published private(set) var rows = [DriveChoice]()
    @Published var selected: String?
    @Published private(set) var more: String?
    @Published private(set) var busy = false
    @Published private(set) var creating = false
    @Published private(set) var error: String?
    @Published private(set) var writable = false
    @Published private(set) var checked: DriveChoice?
    @Published private(set) var verifiedInput: String?
    private var seenPages = Set<String>()
    private let queue = DispatchQueue(label: "FylSync.folderPicker", qos: .userInitiated)
    private var session: FolderSession
    var choice: DriveChoice? {
        if let selected { return rows.first { $0.id == selected } }
        return location.current
    }

    convenience init(accountID: String? = nil) {
        self.init(factory: Self.factory(for: accountID))
    }

    private static func factory(for id: String?) -> (@escaping Cancelled) throws -> FolderBrowsing {
        { cancelled in
            guard let id else { throw DriveLogin.unavailable }
            return try GoogleDrive.Navigator(accountID: id, cancelled: cancelled)
        }
    }

    func useAccount(_ id: String?) {
        _ = session.next()
        session = FolderSession(Self.factory(for: id))
        busy = false
        creating = false
        checked = nil
        verifiedInput = nil
        error = nil
        location = FolderLocation()
        rows = []
        seenPages = []
        more = nil
        writable = false
        selected = nil
    }

    init(factory: @escaping (@escaping Cancelled) throws -> FolderBrowsing) {
        session = FolderSession(factory)
    }
    deinit { _ = session.next() }

    private func start<T>(delay: Double = 0, action: @escaping (FolderBrowsing) throws -> T,
                          done: @escaping (T) -> Void) {
        let s = session
        let id = s.next()
        busy = true
        error = nil
        queue.asyncAfter(deadline: .now() + delay) {
            guard s.current(id) else { return }
            let result = Result { try action(s.start(id)) }
            DispatchQueue.main.async { [weak self] in
                guard let self, s.current(id) else { return }
                self.busy = false
                self.creating = false
                switch result {
                case .success(let value): done(value)
                case .failure(let problem): self.error = problem.localizedDescription
                }
            }
        }
    }

    func stop() {
        guard !creating else { return }
        _ = session.next()
        busy = false
        error = nil
        checked = nil
        verifiedInput = nil
    }

    func load(_ target: FolderLocation, append: Bool = false) {
        guard !creating else { return }
        let cursor = append ? more : nil
        if append {
            guard !busy, target == location, cursor != nil else { return }
        } else {
            location = target
            selected = nil
            rows = []
            more = nil
            seenPages = []
            writable = false
        }
        start(action: { try $0.list(target, page:cursor) }) { [weak self] page in
            guard let self else { return }
            if let actual = page.parent, let displayed = target.current {
                guard displayed.id == actual.id else { self.error = FolderProblem.changed.localizedDescription; return }
                self.location.trail[target.trail.count - 1] = actual
            }
            self.writable = page.parent?.canCreate == true
            var ids = Set(self.rows.map(\.id))
            self.rows += page.items.filter { ids.insert($0.id).inserted }
            self.more = page.more
            if let cursor = page.more, cursor.isEmpty || !self.seenPages.insert(cursor).inserted {
                self.more = nil
                self.error = "Drive repeated a page. Refresh the folder list."
            }
        }
    }

    func enter(_ row: DriveChoice) {
        guard !busy, rows.contains(row) else { return }
        var next = location
        next.trail.append(row)
        load(next)
    }

    func back(to count: Int) {
        guard (0...location.trail.count).contains(count) else { return }
        var next = location
        next.trail = Array(location.trail.prefix(count))
        load(next)
    }

    func search(_ query: String) {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        load(FolderLocation(section: location.section, search: text))
    }

    func check(_ input: String, delay: Double = 0, accept: ((DriveChoice) -> Void)? = nil) {
        guard !creating else { return }
        stop()
        let link = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        guard let target = try? DriveFolder(link) else {
            error = "Paste a Google Drive folder link or folder ID."
            return
        }
        start(delay: delay, action: { try $0.resolve(link) }) { [weak self] value in
            guard let self else { return }
            guard value.id == target.id else { self.error = FolderProblem.changed.localizedDescription; return }
            self.checked = value
            self.verifiedInput = link
            accept?(value)
        }
    }

    func create(_ name: String) {
        guard !busy, writable, location.canCreate else { return }
        let target = location
        creating = true
        start(action: { try $0.create(name, in: target) }) { [weak self] value in
            guard let self else { return }
            self.rows.insert(value, at:0)
            self.selected = value.id
        }
    }

    #if FYLSYNC_LAYOUT_TESTS
    func sample() {
        rows = ["Afterglow Project","Blue Hour Project","Drift Project","Night Train Project","Salt Project"].enumerated().map {
            DriveChoice(id: "Sample\($0.offset)", name: $0.element, canCreate: true, owner: "Studio")
        }
        location = FolderLocation(trail: [DriveChoice(id: "Demo", name: "Music", canCreate: true)])
        selected = rows.first?.id
        writable = true
    }
    #endif
}
