import AppKit
import SwiftUI

struct RunRecord: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var title: String
    var details: String
    var success: Bool
    var vault: URL?
    var partial: Bool?
    var warning: String?
}

private struct Library: Codable {
    var pairs: [Job] = []
    var history: [UUID: [RunRecord]] = [:]
}

enum FylSyncSheet: String, Identifiable {
    case add, rename, history, drive, confirm, settings, vault, conflicts, volume, compatibility
    var id: String { rawValue }
}

private final class WorkerToken: @unchecked Sendable {
    private let lock = NSLock()
    private var stop = false
    func cancel() { lock.withLock { stop = true } }
    func cancelled() -> Bool { lock.withLock { stop } }
    private var tick = [Bool: TimeInterval]()
    func shouldReport(statistics: Bool = false) -> Bool {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if let previous = tick[statistics], now - previous < 0.08 { return false }
            tick[statistics] = now
            return true
        }
    }
}

struct DriveTestTarget {
    let accountID: String
    let id: String
    fileprivate let link: String
    let advanced: Bool
    let secondAccount: Bool
    fileprivate init(id: String, accountID: String, link: String, advanced: Bool, secondAccount: Bool) {
        self.accountID = accountID
        self.secondAccount = secondAccount
        self.id = id
        self.advanced = advanced
        self.link = link
    }
}

struct DriveTestResult {
    var succeeded: Bool
    var message: String
}

struct WorkStatus {
    var operation: String
    var detail: String
    var completed = 0
    var total = 0
    var stopping = false
    var statistics: TransferStats?
    var scan: ScanStats?
}

@MainActor
final class FylSyncModel: ObservableObject {
    let demo: Bool
    @Published private var library = Library()
    @Published private(set) var selected: UUID?
    @Published private(set) var plan: Plan?
    @Published private(set) var compatibilityReport: CompatibilityReport?
    @Published private(set) var volumeReview: VolumeReview?
    @Published private(set) var conflictBatch: ConflictBatch?
    private var priorResolutions: [String:Resolution]?
    var canUndoBatch: Bool { priorResolutions != nil && idle && plan != nil }
    @Published var resolutions = [String: Resolution]() {
        didSet { priorResolutions = nil }
    }
    @Published var sheet: FylSyncSheet? {
        didSet {
            if sheet != oldValue { resetFileUse() }
            if oldValue == .volume && sheet != .volume { volumeReview = nil }
            if oldValue == .conflicts && sheet != .conflicts { conflictBatch = nil }
        }
    }
    @Published var confirmRemove = false
    @Published var error: String?
    @Published var driveError: String?
    @Published var driveTestResult: DriveTestResult?
    #if FYLSYNC_TESTS
    typealias DiagnosticStub = (String, Bool, Bool, @escaping Report, @escaping Cancelled) throws -> Void
    private var diagnosticStub: DiagnosticStub?
    func simulateDrive(_ stub: @escaping DiagnosticStub) {
        diagnosticStub = stub
        simulateAccounts([Self.fixture])
    }
    #endif
    @Published var storeError: String?
    @Published private(set) var accounts = [DriveLogin]()
    @Published private(set) var hasLegacy = false
    @Published private(set) var expired = Set<String>()
    @Published var addingAccount = false
    @Published var managedID: String? {
        didSet { if oldValue != managedID { driveAccount = nil } }
    }

    func login(_ id: String?) -> DriveLogin? { accounts.first { $0.id == id } }
    var connected: Bool {
        if demo || job?.isDrive != true { return !accounts.isEmpty }
        return login(job?.driveAccountID) != nil
    }
    var needsReconnect: Bool { job?.driveAccountID.map(expired.contains) ?? false }
    var managedExpired: Bool { managedID.map(expired.contains) ?? false }
    func chooseManagedAccount() {
        managedID = login(job?.driveAccountID)?.id ?? login(managedID)?.id ?? accounts.first?.id
    }

    func bindAccount(_ id: String, to pair: Job) {
        guard !demo, !busy, job == pair, pair.isDrive, pair.driveAccountID == nil,
              login(id) != nil, let index = jobs.firstIndex(of: pair) else { return }
        do {
            if let expected = try SyncService.recordedAccount(pair), expected != id { throw DriveLogin.unavailable }
            var next = library
            next.pairs[index].driveAccountID = id
            if save(next) { clear(); refreshFolder() }
        } catch {
            driveError = "Couldn’t verify this pair’s previous account. " + error.localizedDescription
        }
    }
    @Published private(set) var driveAccount: DriveAccount?
    #if FYLSYNC_LAYOUT_TESTS
    func sampleAccount(_ account: DriveAccount?, expired: Bool = false) {
        accounts = account.map { [$0.login] } ?? []
        managedID = account?.id
        driveAccount = account
        self.expired = expired ? Set(accounts.map { $0.id }) : []
    }
    #endif
    @Published private(set) var work: WorkStatus?
    @Published private(set) var completed: RunRecord?
    private var worker: WorkerToken?
    private var runWarning: String?
    private let queue = DispatchQueue(label: "FylSync.operations", qos: .userInitiated)
    var jobs: [Job] { library.pairs }
    var job: Job? { jobs.first { $0.id == selected } }
    var records: [RunRecord] { selected.flatMap { library.history[$0] } ?? [] }
    var latest: RunRecord? { records.first { $0.success } }
    var busy: Bool { worker != nil }
    var idle: Bool { !busy && sheet == nil && !confirmRemove && storeError == nil }
    @Published private(set) var driveTitle: String?
    @Published private(set) var checkingFolder = false
    @Published private(set) var folderWarning: String?
    private var lookup: WorkerToken?
    private let folderQueue = DispatchQueue(label: "FylSync.folderInfo", qos: .userInitiated)
    typealias AccountLookup = (String, String, @escaping Cancelled) throws -> DriveChoice
    typealias Lookup = (String, @escaping Cancelled) throws -> DriveChoice
    #if FYLSYNC_TESTS
    static let fixture = DriveLogin(id: sha256(Data("fixture".utf8)), email: "one@example.org")
    private var fetchFolder: AccountLookup?
    func simulateAccounts(_ logins: [DriveLogin], lookup: AccountLookup? = nil) {
        cancelLookup()
        accounts = logins
        chooseManagedAccount()
        fetchFolder = lookup
    }
    func simulateFolders(_ handler: @escaping Lookup) {
        simulateAccounts([Self.fixture]) { _, link, stop in try handler(link, stop) }
    }
    #else
    private let fetchFolder: AccountLookup? = { id, link, stopped in
        try GoogleDrive.Navigator(accountID: id, cancelled: stopped).resolve(link)
    }
    #endif

    // Display-only cache. No change to the sync job, review token or last baseline.
    private struct CachedTitle: Codable {
        let folderID: String
        let name: String
    }
    private func cacheURL(_ pair: Job) -> URL {
        SyncService.home.appendingPathComponent(pair.id.uuidString + ".folder.json")
    }
    private func cachedName(_ pair: Job) -> String? {
        guard let data = try? Data(contentsOf: cacheURL(pair)),
              let cache = try? JSONDecoder().decode(CachedTitle.self, from: data),
              cache.folderID == (try? GoogleDrive.folderID(from: pair.remote)), !cache.name.isEmpty else { return nil }
        return cache.name
    }
    private func remember(_ title: String, for pair: Job) {
        guard !demo, pair.isDrive, !title.isEmpty, let id = try? GoogleDrive.folderID(from: pair.remote) else { return }
        if pair.id == selected { driveTitle = title }
        if cachedName(pair) != title, let data = try? JSONEncoder().encode(CachedTitle(folderID: id, name: title)) {
            try? data.write(to: cacheURL(pair), options: .atomic)
        }
    }
    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
        checkingFolder = false
    }
    func refreshFolder() {
        guard !busy else { return }
        cancelLookup()
        folderWarning = nil
        guard let job, job.isDrive else { driveTitle = nil; return }
        if demo { driveTitle = job.remote; return }
        driveTitle = cachedName(job)
        guard connected, let id = job.driveAccountID, let fetchFolder else { return }
        let token = WorkerToken()
        lookup = token
        checkingFolder = true
        folderQueue.async {
            if token.cancelled() { return }
            let result = Result { try fetchFolder(id, job.remote, token.cancelled) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lookup === token, self.selected == job.id, !token.cancelled() else { return }
                self.cancelLookup()
                switch result {
                case .success(let info):
                    guard info.id == (try? GoogleDrive.folderID(from: job.remote)) else {
                        self.clear()
                        self.folderWarning = FolderProblem.changed.localizedDescription
                        return
                    }
                    if let title = self.plan?.driveName, title != info.name { self.clear() }
                    self.expired.remove(id)
                    self.remember(info.name, for: job)
                case .failure(let error):
                    if self.plan != nil { self.clear() }
                    if error is DriveReconnectRequired { self.expired.insert(id) }
                    self.folderWarning = error.localizedDescription
                }
            }
        }
    }
    func endpointName(_ pair: Job) -> String {
        if !pair.isDrive { return pair.remote }
        if let driveTitle, selected == pair.id { return driveTitle }
        if checkingFolder { return "Checking folder…" }
        return connected ? "Drive folder" : "Connect to see folder name"
    }
    var canApply: Bool {
        guard let plan else { return false }
        return idle && !demo && plan.canCommit && (!plan.job.isDrive || (connected && !needsReconnect && !checkingFolder && folderWarning == nil))
    }
    private var file: URL { SyncService.home.appendingPathComponent("library.json") }
    @Published private(set) var fileUse = FileUseReport()
    @Published private(set) var checkingUse = false
    private var useToken: WorkerToken?

    private func resetFileUse() {
        useToken?.cancel()
        useToken = nil
        checkingUse = false
        fileUse = FileUseReport()
    }

    // Run off the main thread. A dismissed or superseded review must never
    // inherit the results of an earlier check.
    func checkFileUse() {
        guard !demo, !busy, !checkingUse else { return }
        let targets: () -> [UsageTarget]
        if sheet == .confirm, let plan {
            let choices = resolutions
            targets = { UsageTarget.sync(plan, choices) }
        } else if sheet == .vault, let restorePlan {
            targets = { UsageTarget.restore(restorePlan) }
        } else { return }
        let token = WorkerToken()
        useToken = token
        checkingUse = true
        queue.async {
            let report = (try? FileUse.scan(targets(), cancelled: token.cancelled)) ?? FileUseReport(unavailable: true)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.useToken === token, !token.cancelled() else { return }
                self.fileUse = report
                self.useToken = nil
                self.checkingUse = false
            }
        }
    }

    #if FYLSYNC_LAYOUT_TESTS
    func sampleFileUse(_ sample: FileUseReport) { fileUse = sample }
    #endif

    init(demo: Bool = CommandLine.arguments.contains("--demo")) {
        self.demo = demo
        if demo {
            library.pairs = DemoLibrary.jobs
            for item in jobs {
                library.history[item.id] = [RunRecord(date: Date().addingTimeInterval(-10800),
                   title: "Sync complete", details: "6 changes", success: true)]
            }
            accounts = [DriveLogin(id: sha256(Data("demo".utf8)), email: "studio@example.org")]
        } else {
            #if !FYLSYNC_TESTS
            do { (accounts, hasLegacy) = try GoogleCredential.inventory() }
            catch { self.error = error.localizedDescription }
            #endif
            do {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
            } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
                // A missing library is normal at first launch.
            } catch {
                storeError = "FylSync couldn’t load your saved pairs. Your library has been left untouched.\n\n\(error.localizedDescription)"
            }
        }
        if !demo && storeError == nil {
            var next = library
            for (i, pair) in jobs.enumerated() where pair.isDrive && pair.driveAccountID == nil {
                // Missing or ambiguous history requires explicit confirmation.
                next.pairs[i].driveAccountID = try? SyncService.recordedAccount(pair)
            }
            if next.pairs != jobs { _ = save(next) }
        }
        select(jobs.first?.id)
        chooseManagedAccount()
    }

    private func save(_ updated: Library) -> Bool {
        guard !demo, storeError == nil else { return false }
        do {
            try FileManager.default.createDirectory(at: SyncService.home, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            library = updated
            return true
        } catch {
            storeError = "FylSync couldn’t save your pairs or history. Check disk space and permissions, then reopen FylSync.\n\n\(error.localizedDescription)"
            return false
        }
    }

    func select(_ id: UUID?) {
        guard !busy else { return }
        if id == selected {
            if idle && !checkingFolder && job?.isDrive == true { refreshFolder() }
            return
        }
        selected = id
        clear()
        refreshFolder()
        if demo, let job { plan = DemoLibrary.plan(for: job) }
    }

    private func clear() {
        compatibilityReport = nil
        if sheet == .conflicts { sheet = nil }
        error = nil
        plan = nil
        completed = nil
        resolutions = [:]
    }

    func addOrRename(_ item: Job, chosen: DriveChoice? = nil) {
        guard !demo && !busy else { return }
        var next = library
        if let index = jobs.firstIndex(where: { $0.id == item.id }) {
            next.pairs[index].name = item.name
        } else {
            next.pairs.append(item)
        }
        sheet = nil
        if save(next) {
            clear()
            if let chosen, chosen.id == (try? GoogleDrive.folderID(from: item.remote)) {
                remember(chosen.name, for: item)
            }
            select(item.id)
        }
    }

    func saveSettings(_ settings: SyncSettings, for original: Job) throws {
        guard !demo, !busy, sheet == .settings, job == original,
              let index = jobs.firstIndex(of: original) else { return }
        try settings.validate()
        var updated = library
        updated.pairs[index].settings = settings
        try SyncService.checkSeparation(updated.pairs)
        try SyncService.checkLocation(updated.pairs[index])
        sheet = nil
        if save(updated) { clear() }
    }

    func reviewConflicts(visible: Set<String>) {
        guard idle, let plan, plan.job == job,
              let batch = ConflictBatch(plan: plan, visible: visible, resolutions: resolutions) else { return }
        conflictBatch = batch
        sheet = .conflicts
    }

    func resolveConflicts(_ id: UUID, choices: [ConflictGroup:Resolution], includeHidden: Bool = false) {
        guard sheet == .conflicts, !busy, let batch = conflictBatch, batch.id == id,
              let plan, plan.job == job, plan.job == batch.job, plan.token == batch.token,
              resolutions == batch.original, batch.allChecked.allSatisfy({ !plan.skipped.contains($0.path) }) else { return }
        let edits = batch.edits(choices, includeHidden: includeHidden)
        guard !edits.isEmpty else { return }
        // Publish once, even for thousands of conflicts. No sync starts here.
        resolutions = resolutions.merging(edits) { _, new in new }
        priorResolutions = batch.original
        sheet = nil
    }

    func undoBatch() {
        guard canUndoBatch, let priorResolutions else { return }
        resolutions = priorResolutions
    }

    func selectChanges(_ selection: ChangeSelection) {
        guard var preview = plan, idle, preview.job == job else { return }
        preview.select(selection)
        plan = preview
    }

    func remove() {
        guard !demo, !busy, let job else { return }
        var next = library
        next.pairs.removeAll { $0.id == job.id }
        next.history.removeValue(forKey: job.id)
        if save(next) {
            try? FileManager.default.removeItem(at: cacheURL(job))
            _ = unlink(ChecksumCache.url(job.id, in: SyncService.home).path)
            _ = unlink(ScanHistory.url(job.id, in: SyncService.home).path)
            select(next.pairs.first?.id)
        }
    }

    @Published private(set) var vault = VaultCatalog()
    @Published private(set) var restorePlan: RestorePlan?
    @Published private(set) var vaultError: String?

    func openVault() {
        guard let job, !busy, storeError == nil, idle || sheet == .history || sheet == .vault else { return }
        restorePlan = nil
        vaultError = nil
        vault = VaultCatalog()
        sheet = .vault
        if demo {
            let sample = DemoLibrary.plan(for: job).changes
            let entries = sample.filter { $0.action == .deleteRemote }.prefix(1) + sample.prefix(6)
            vault.items = entries.enumerated().map { index, change in
                let remote = change.remote != nil
                return VaultVersion(jobID: job.id, run: "demo-\(index)",
                    created: UInt64(Date().addingTimeInterval(-10800 - Double(index/3)*86400).timeIntervalSince1970 * 1_000_000),
                    path: change.path, remote: remote, stamp: (change.remote ?? change.local)!,
                    deleted: change.action == .deleteRemote)
            }
            return
        }
        run("Opening Version Vault", detail: "Reading saved versions…") { progress, cancelled, _, _ in
            try SyncService.vaultContents(job, progress: progress, cancelled: cancelled)
        } finish: { result, stopped in
            if stopped { self.sheet = nil; return }
            switch result {
            case .success(let contents): self.vault = contents
            case .failure(let error): self.vaultError = error.localizedDescription
            }
        }
    }

    func clearVault(_ expected: Job, runs: Set<String>) {
        guard !demo, !busy, sheet == .vault, restorePlan == nil, job == expected,
              !runs.isEmpty, runs == vault.runs, storeError == nil else { return }
        vaultError = nil
        run("Clearing Version Vault", detail: "Checking verified copies before moving them to Trash…") { _, cancelled, _, _ in
            try SyncService.clearVault(expected, runs: runs, cancelled: cancelled)
        } finish: { result, stopped in
            switch result {
            case .success: self.openVault()
            case .failure(let error):
                self.vault = VaultCatalog()
                self.vaultError = stopped ? "Stopped. Some copies may already be in Trash. Refresh the vault." : error.localizedDescription
            }
        }
    }

    func reviewRestore(_ version: VaultVersion) {
        guard let job, !busy, sheet == .vault, restorePlan == nil,
              job.id == version.jobID, vault.items.contains(version) else { return }
        vaultError = nil
        if demo {
            restorePlan = RestorePlan(job: job, item: version, destination: version.path)
            return
        }
        run("Review restore", detail: "Checking the destination…") { _, cancelled, _, _ in
            try SyncService.reviewRestore(version, for: job, cancelled: cancelled)
        } finish: { result, stopped in
            guard !stopped else { return }
            switch result {
            case .success(let preview): self.restorePlan = preview
            case .failure(let error): self.vaultError = error.localizedDescription
            }
        }
    }

    func backToVault() {
        guard !busy else { return }
        resetFileUse()
        restorePlan = nil
        vaultError = nil
    }

    func restore(_ preview: RestorePlan, allowing approved: FileUseReport = FileUseReport()) {
        guard !demo, !busy, !checkingUse, fileUse == approved, sheet == .vault, job == preview.job,
              storeError == nil, restorePlan == preview else { return }
        clear()
        vaultError = nil
        run("Restoring file", detail: "Checking for open files…") { progress, cancelled, _, _ in
            let current = try FileUse.scan(UsageTarget.restore(preview), cancelled: cancelled)
            guard current.covered(by: approved) else { throw current }
            return try SyncService.restore(preview, progress: progress, cancelled: cancelled)
        } finish: { result, stopped in
            if case .failure(let issue as FileUseReport) = result {
                self.fileUse = issue
                return
            }
            self.resetFileUse()
            self.restorePlan = nil
            switch result {
            case .success(let url):
                let entry = RunRecord(title: "File restored", details:
                    "\(url.lastPathComponent) was restored to \(preview.job.leftTitle). Choose Compare to review the next sync.",
                    success: true)
                self.completed = entry
                self.sheet = nil
                self.vault = VaultCatalog()
                self.record(entry)
            case .failure(let error):
                self.vaultError = stopped ? "Restore cancelled. Review the local folder before retrying." : error.localizedDescription
            }
        }
    }

    func showVault(_ run: RunRecord? = nil) {
        guard !demo, let job else { return }
        let parent = SyncService.vault(for: job).standardizedFileURL
        let url = run?.vault?.standardizedFileURL ?? parent
        guard (try? SyncService.checkLocation(job)) != nil, url == parent || (url.isFileURL && url.deletingLastPathComponent().path == parent.path),
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            sheet = nil
            error = "This recovery folder is unavailable. Check the version vault and Trash. Older verified copies may have been moved by the pair’s retention settings."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func record(_ entry: RunRecord) {
        guard let selected else { return }
        var next = library
        next.history[selected] = [entry] + Array(records.prefix(99))
        _ = save(next)
    }

    func confirmVolume() {
        guard sheet == .volume, let review = volumeReview, review.job == job, !busy, !demo,
              let index = jobs.firstIndex(of: review.job) else { return }
        sheet = nil
        do {
            var next = library
            next.pairs[index] = try review.confirmed()
            try SyncService.checkSeparation(next.pairs)
            if save(next) { compare() }
        } catch { self.error = error.localizedDescription }
    }

    func scanCompatibility() {
        guard !demo, let job, idle else { return }
        if job.isDrive && (!connected || needsReconnect) { sheet = .drive; return }
        cancelLookup()
        clear()
        run("Compatibility scan", detail: "Inspecting names and file types…") { progress, cancelled, _, _ in
            try SyncService.compatibility(job, progress: progress, cancelled: cancelled)
        } finish: { result, stopped in
            guard !stopped, self.job == job else { return }
            switch result {
            case .success(let report):
                self.compatibilityReport = report
                self.sheet = .compatibility
            case .failure(let failure):
                self.error = failure.localizedDescription
            }
        }
    }

    func reviewIssues() {
        guard idle, let plan, !plan.issues.isEmpty else { return }
        compatibilityReport = CompatibilityReport(leftCount: plan.leftCount, rightCount: plan.rightCount,
                                                 issues: plan.issues, metadataOnly: false)
        sheet = .compatibility
    }

    func compare() {
        guard let job, idle else { return }
        clear()
        if demo { plan = DemoLibrary.plan(for: job); return }
        if job.isDrive && (!connected || needsReconnect) { sheet = .drive; return }
        cancelLookup()
        if !job.wholeDrives.isEmpty && job.volumePins == nil {
            do {
                volumeReview = try VolumeReview(job)
                sheet = .volume
            } catch { self.error = error.localizedDescription }
            return
        }
        run("Comparing folders", detail: "Reading file information…", comparing: true) { progress, cancelled, _, scanning in
            try SyncService.compare(job, progress: progress, cancelled: cancelled, scanning: scanning)
        } finish: { result, stopped in
            switch result {
            case .success(let preview):
                if !stopped {
                    if let title = preview.driveName {
                        self.remember(title, for: job)
                        self.folderWarning = nil
                    }
                    self.plan = preview
                }
            case .failure(let failure):
                self.error = stopped ? "Comparison cancelled." : failure.localizedDescription
                if job.isDrive && !stopped { self.refreshFolder() }
            }
        }
    }

    func apply(_ consent: ReviewConsent = ReviewConsent(), allowing approved: FileUseReport = FileUseReport()) {
        guard !demo, !busy, !checkingUse, fileUse == approved, let plan, sheet == .confirm, plan.job == job,
              storeError == nil, plan.canCommit, !checkingFolder, folderWarning == nil,
              !plan.job.isDrive || (connected && !needsReconnect) else { return }
        let counts = ReviewCounts(plan, resolutions)
        guard consent.permits(plan, counts: counts) else { return }
        sheet = nil
        let choices = Dictionary(uniqueKeysWithValues: plan.selectedChanges.compactMap { change -> (String, Resolution)? in
            guard change.action == .conflict else { return nil }
            return (change.path, change.resolution(in: plan.job, overrides: resolutions))
        })
        clear()
        run(plan.changes.isEmpty ? "Saving comparison" : "Syncing folders", detail: "Checking for open files…") { progress, cancelled, statistics, scanning in
            let current = try FileUse.scan(UsageTarget.sync(plan, choices), cancelled: cancelled)
            guard current.covered(by: approved) else { throw current }
            progress("Checking the comparison…", 0, 0)
            return try SyncService.apply(plan, resolutions: choices, progress: progress, cancelled: cancelled, statistics: statistics, scanning: scanning)
        } finish: { result, stopped in
            if case .failure(let issue as FileUseReport) = result {
                self.plan = plan
                self.resolutions = choices
                self.sheet = .confirm
                self.fileUse = issue
                return
            }
            let entry: RunRecord
            switch result {
            case .success(let vault):
                let title = plan.changes.isEmpty ? "Comparison saved" :
                    plan.isPartial ? "Selected changes synced" : "Sync complete"
                var details = plan.changes.isEmpty ? "Comparison saved without transferring files." :
                    "\(counts.selected) selected · \(counts.replaces) replaced · \(counts.deletes) deleted · \(counts.moves) moved"
                if let skipped = plan.skippedSummary { details += "\n" + skipped }
                entry = RunRecord(title: title, details: details, success: true, vault: FileManager.default.fileExists(atPath: vault.path) ? vault : nil,
                                  partial: plan.isPartial, warning: self.runWarning)
                self.completed = entry
                if !plan.issues.isEmpty {
                    self.compatibilityReport = CompatibilityReport(leftCount: plan.leftCount, rightCount: plan.rightCount,
                                                                 issues: plan.issues, metadataOnly: false)
                }
            case .failure(let failure):
                entry = RunRecord(title: stopped ? "Sync stopped" : "Sync failed", details: failure.localizedDescription, success: false)
                let next = plan.job.isDrive
                    ? "On this Mac, choose Compare, review the changes and choose Sync again. Eligible large Drive transfers can resume. Local staging and verification repeat."
                    : "Compare again before continuing."
                self.error = entry.title + ". Some files may already have changed. Check both folders and the version vault. " + next + "\n\n" + entry.details
            }
            self.record(entry)
        }
    }

    func loadDriveAccount() async {
        #if !FYLSYNC_TESTS
        guard let id = managedID, !demo, !busy, driveAccount == nil else { return }
        let account = await Task.detached { try? GoogleCredential.load(id, interactive: false).account }.value
        guard managedID == id, !busy, !Task.isCancelled, driveAccount == nil else { return }
        driveAccount = account
        #endif
    }

    func drive(_ source: DriveSignIn?, legacy: Bool = false) {
        guard !demo, !busy else { return }
        let id = legacy ? nil : managedID
        if case .reconnect = source, id == nil && !legacy { return }
        let interruptedLookup = checkingFolder
        cancelLookup()
        driveError = nil
        driveTestResult = nil
        run(source == nil ? "Disconnecting" : "Connecting Google Drive",
            detail: source == nil ? "Removing authorization…" : "Finish signing in with your browser.") { _, cancelled, _, _ -> DriveAccount? in
            if let source { return try GoogleDrive.connect(source, accountID: id, cancelled: cancelled) }
            try driveCheck(cancelled)
            guard let id else { throw DriveLogin.unavailable }
            try GoogleCredential.remove(id)
            return nil
        } finish: { result, stopped in
            switch result {
            case .success(let account):
                if let account {
                    self.accounts.removeAll { $0.id == account.id }
                    self.accounts.append(account.login)
                    self.managedID = account.id
                    self.driveAccount = account
                    self.expired.remove(account.id)
                    if legacy { self.hasLegacy = false }
                } else if let id {
                    self.accounts.removeAll { $0.id == id }
                    self.expired.remove(id)
                    self.chooseManagedAccount()
                }
                self.addingAccount = false
                let affectsPair = self.job?.isDrive == true && self.job?.driveAccountID == (account?.id ?? id)
                if affectsPair { self.clear() }
                if affectsPair || interruptedLookup { self.refreshFolder() }
            case .failure(let failure):
                if interruptedLookup { self.refreshFolder() }
                self.driveError = stopped ? "Connection cancelled." : failure.localizedDescription
            }
        }
    }

    // The test target is ephemeral and must come from the dedicated text field.
    // A saved project folder is never an eligible diagnostic target.
    func prepareDriveTest(_ input: String, advanced: Bool = false, secondAccount: Bool = false) -> DriveTestTarget? {
        guard !demo, let accountID = login(managedID)?.id, !busy, sheet == .drive, advanced || !secondAccount else { return nil }
        driveTestResult = nil
        driveError = nil
        do {
            let link = input.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = try GoogleDrive.folderID(from: link)
            guard !jobs.contains(where: { $0.isDrive && (try? GoogleDrive.folderID(from: $0.remote)) == id }) else {
                throw FylSyncError("This folder belongs to a saved pair. Create a separate empty folder for the test.")
            }
            return DriveTestTarget(id: id, accountID: accountID, link: link, advanced: advanced, secondAccount: secondAccount)
        } catch {
            driveTestResult = DriveTestResult(succeeded: false, message: error.localizedDescription)
            return nil
        }
    }

    func runConfirmedDriveTest(_ target: DriveTestTarget) {
        guard let approved = prepareDriveTest(target.link, advanced: target.advanced, secondAccount: target.secondAccount),
              approved.id == target.id, approved.accountID == target.accountID else { return }
        #if FYLSYNC_TESTS
        guard let stub = diagnosticStub else { return }
        #endif
        run(approved.advanced ? "Testing resumable transfers" : "Testing Google Drive", detail: approved.secondAccount ? "Sign in to the second account in your browser." : "Checking the test folder…") { progress, cancelled, _, _ in
            #if FYLSYNC_TESTS
            try stub(approved.link, approved.advanced, approved.secondAccount, progress, cancelled)
            #else
            let remote = try GoogleDrive(folder: approved.link, accountID: approved.accountID, cancelled: cancelled)
            if approved.advanced {
                let peer = approved.secondAccount ? try remote.diagnosticPeer(folder: approved.link, accountID: approved.accountID, cancelled: cancelled) : nil
                try remote.runTransferDiagnostic(peer: peer, progress: progress)
            } else { try remote.runDiagnostic(progress: progress) }
            #endif
        } finish: { (result: Result<Void, Error>, stopped) in
            let cleanup = "A test file may remain. Check the dedicated folder and Drive Trash."
            switch result {
            case .success where !stopped:
                self.driveTestResult = DriveTestResult(succeeded: true,
                    message: approved.advanced
                        ? "Transfer test passed" + (approved.secondAccount ? " with two accounts. " : ". ") +
                          "Drive resumed transfers, rejected an outdated write, renamed the file and moved it to Trash."
                        : "Test passed. Drive transferred the file, rejected outdated requests, and moved the test file to Trash.")
            case .success:
                self.driveTestResult = DriveTestResult(succeeded: false, message: "Test cancelled. " + cleanup)
            case .failure(let error):
                self.driveTestResult = DriveTestResult(succeeded: false,
                    message: (stopped ? "Test cancelled. " : "Test failed. ") + cleanup + "\n" + error.localizedDescription)
            }
        }
    }

    private typealias StatisticsCallback = (TransferStats) -> Void
    private func run<Value>(_ operation: String, detail: String, comparing: Bool = false,
                            execute: @escaping (@escaping Report, @escaping Cancelled, @escaping StatisticsCallback, @escaping ScanCallback) throws -> Value,
                            finish: @escaping @MainActor (Result<Value, Error>, Bool) -> Void) {
        let token = WorkerToken()
        let operationAccount = sheet == .drive ? managedID : job?.driveAccountID
        worker = token
        runWarning = nil
        work = WorkStatus(operation: operation, detail: detail, scan: comparing ? ScanStats() : nil)
        queue.async { [self] in
            let report: Report = { [self] message, done, total in
                if token.shouldReport() {
                    DispatchQueue.main.async { [self] in
                        guard worker === token, !token.cancelled() else { return }
                        work = WorkStatus(operation: operation, detail: message, completed: done, total: total,
                                          statistics: work?.statistics, scan: work?.scan)
                    }
                }
            }
            let statistics: StatisticsCallback = { [self] update in
                guard update.warning != nil || update.phase == "Verified" ||
                      token.shouldReport(statistics: true) else { return }
                DispatchQueue.main.async { [self] in
                    guard worker === token else { return }
                    if let warning = update.warning { runWarning = warning }
                    work?.statistics = update
                }
            }
            let scanning: ScanCallback = { [self] update in
                if comparing && update == nil { return }
                DispatchQueue.main.async { [self] in
                    guard worker === token, !token.cancelled() else { return }
                    work?.scan = update
                }
            }
            let result = Result { try execute(report, token.cancelled, statistics, scanning) }
            DispatchQueue.main.async { [self] in
                worker = nil
                work = nil
                if case .failure(let error) = result, error is DriveReconnectRequired, let operationAccount { expired.insert(operationAccount) }
                finish(result, token.cancelled())
            }
        }
    }

    func cancel() {
        worker?.cancel()
        work?.stopping = true
    }
}
