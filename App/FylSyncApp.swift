import SwiftUI
import AppKit

@MainActor
private final class FylSyncDelegate: NSObject, NSApplicationDelegate {
    weak var model: FylSyncModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        #if FYLSYNC_SCREENSHOTS
        let env = ProcessInfo.processInfo.environment
        if CommandLine.arguments.contains("--demo"), let destination = env["FYLSYNC_PREVIEW"] {
            NSApp.appearance = NSAppearance(named: env["FYLSYNC_DARK"] == "1" ? .darkAqua : .aqua)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                defer { NSApp.terminate(nil) }
                guard let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }),
                      let view = window.contentView?.superview,
                      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: destination))
            }
        }
        #endif
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model?.busy == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "FylSync is still working"
        alert.informativeText = "Wait for the current operation to finish or cancel it in FylSync before quitting."
        alert.runModal()
        return .terminateCancel
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

#if !FYLSYNC_LAYOUT_TESTS
@main
struct FylSyncApp: App {
    @NSApplicationDelegateAdaptor(FylSyncDelegate.self) private var delegate
    @StateObject private var model = FylSyncModel()
    @StateObject private var updates = UpdateChecker()

    init() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--self-test"]) {
            do { try runFylSyncSelfTest(); exit(0) }
            catch {
                FileHandle.standardError.write(Data("FylSync check failed. \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
    }

    var body: some Scene {
        Window("FylSync", id: "fylsync") {
            FylSyncWindow(model: model)
                .onAppear { delegate.model = model }
                .task(id: updates.automatic) {
                    guard !model.demo, updates.automatic else { return }
                    while !Task.isCancelled {
                        if model.idle { await updates.check { model.idle } }
                        do { try await Task.sleep(for: .seconds(900)) } catch { return }
                    }
                }
                .alert(item: $updates.notice) { notice in
                    if let url = notice.page {
                        return Alert(title: Text(notice.title), message: Text(notice.detail),
                                     primaryButton: .default(Text("View on GitHub")) { NSWorkspace.shared.open(url) },
                                     secondaryButton: .cancel(Text("Later")))
                    }
                    return Alert(title: Text(notice.title), message: Text(notice.detail), dismissButton: .default(Text("OK")))
                }
                .windowDismissBehavior(model.busy ? .disabled : .automatic)
        }
        .defaultSize(width: 1140, height: 752)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(after: .appInfo) {
                Button(updates.checking ? "Checking for Updates…" : "Check for Updates…") {
                    Task { await updates.check(manual: true) }
                }.disabled(model.demo || !model.idle || updates.checking)
                Toggle("Automatically Check for Updates", isOn: $updates.automatic).disabled(model.demo)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Folder Pair…") { model.sheet = .add }
                    .keyboardShortcut("n").disabled(!model.idle || model.demo)
            }
            CommandMenu("Sync") {
                Button("Compatibility Scan…") { model.scanCompatibility() }
                    .disabled(model.job == nil || !model.idle || model.demo)
                Button("Compare Folders") { model.compare() }
                    .keyboardShortcut("r").disabled(model.job == nil || !model.idle)
                Button("Review and Sync…") { model.sheet = .confirm }
                    .keyboardShortcut(.return, modifiers: [.command, .shift]).disabled(!model.canApply)
                Divider()
                Button("Sync Settings…") { model.sheet = .settings }
                    .keyboardShortcut(",", modifiers: [.command, .shift]).disabled(!model.idle || model.job == nil)
                Button("Sync History…") { model.sheet = .history }
                    .keyboardShortcut("y").disabled(!model.idle || model.job == nil)
                Button("Show Version Vault") { model.openVault() }
                    .disabled(!model.idle || model.job == nil)
                Button("Google Drive…") { model.sheet = .drive }
                    .disabled(!model.idle || model.demo)
            }
            SidebarCommands()
        }
    }
}

#endif
struct FylSyncWindow: View {
    @ObservedObject var model: FylSyncModel
    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 195, ideal: 224, max: 310)
        } detail: {
            ZStack {
                Color.canvas.ignoresSafeArea()
                if let problem = model.storeError {
                    ContentUnavailableView("Library unavailable", systemImage: "exclamationmark.triangle",
                                           description: Text(problem))
                } else if let job = model.job {
                    PairDetail(model: model, job: job).id(job.id)
                } else {
                    VStack(spacing: 15) {
                        SetupIllustration()
                        Text("Set up your first folder pair").font(.system(size: 25, weight: .bold))
                        Text("Compare a folder on this Mac with Google Drive or another folder. Review changes in both directions before you sync.")
                            .font(.body).foregroundStyle(.secondary).lineSpacing(3)
                            .multilineTextAlignment(.center).frame(maxWidth: 385)
                        Button { model.sheet = .add } label: { Label("New folder pair", systemImage: "plus") }
                            .buttonStyle(FylSyncButtonStyle(prominent: true)).padding(.top, 6)
                        Text("Manual sync only").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minWidth: 764, minHeight: 555)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    if model.demo {
                        HStack(spacing: 5) {
                            Image(systemName: "eye")
                            Text("Demo · Sample files")
                        }.font(.callout).foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .automatic) { Spacer() }
                ToolbarItemGroup(placement: .primaryAction) {
                    if model.job != nil {
                        Button { model.sheet = .history } label: { Label("Sync history", systemImage: "clock.arrow.circlepath") }
                            .disabled(!model.idle).help("Sync history (⌘Y)")
                        Button { model.openVault() } label: { Label("Version vault", systemImage: "archivebox") }
                            .disabled(!model.idle).help("Browse and restore saved versions")
                        Menu {
                            Button("Compatibility Scan…") { model.scanCompatibility() }
                            Button("Rename Pair…") { model.sheet = .rename }
                            Divider()
                            Button("Remove Pair…", role: .destructive) { model.confirmRemove = true }
                        } label: { Label("Pair options", systemImage: "ellipsis.circle") }
                            .disabled(!model.idle || model.demo).help("Pair options")
                    }
                }
            }
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .add: PairEditor(model: model)
            case .compatibility:
                if let report = model.compatibilityReport, let job = model.job {
                    CompatibilityView(job: job, report: report) { model.sheet = nil }
                }
            case .volume:
                if let review = model.volumeReview {
                    WholeDriveWarning(job: review.job, comparing: true,
                                      cancel: { model.sheet = nil }, confirm: model.confirmVolume)
                }
            case .rename: if let job = model.job { PairEditor(model: model, editing: job) }
            case .drive: DriveSettings(model: model)
            case .history: HistoryView(model: model)
            case .vault: if let job = model.job { VaultView(model: model, job: job) }
            case .settings: if let job = model.job { PairSettingsView(model: model, job: job) }
            case .conflicts: if let batch = model.conflictBatch { ConflictReview(model: model, batch: batch) }
            case .confirm: if let plan = model.plan { Confirmation(model: model, plan: plan) }
            }
        }
        .alert("Remove “\(model.job?.name ?? "")”?", isPresented: $model.confirmRemove) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Pair", role: .destructive) { model.remove() }
        } message: {
            Text("Removes this pair and its history from FylSync. Both folders and all saved versions stay in place. A new pair starts with a fresh comparison.")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                FylSyncMark(size: 31)
                Text("FylSync").font(.system(size: 21, weight: .bold, design: .rounded))
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            HStack {
                Text("Folder pairs").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { model.sheet = .add } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(width: 20, height: 20)
                }
                .buttonStyle(.plain).disabled(!model.idle || model.demo).help("New folder pair (⌘N)")
            }
            .padding(.horizontal, 17).padding(.top, 8)
            List(selection: Binding(get: { model.selected }, set: { if $0 != nil { model.select($0) } })) {
                ForEach(model.jobs) { item in
                    Label {
                        Text(item.name)
                    } icon: {
                        Image(systemName: item.isDrive ? "cloud" : "folder").foregroundStyle(Color.primary)
                    }
                        .font(.system(size: 13, weight: item.id == model.selected ? .medium : .regular))
                        .lineLimit(1).frame(height: 29).tag(item.id)
                        .help(item.name)
                        // Let List handle selection. Only a repeat click on the
                        // current Drive pair needs an extra gesture to refresh it.
                        .simultaneousGesture(TapGesture().onEnded { model.select(item.id) },
                                             isEnabled: item.isDrive && item.id == model.selected)
                }
            }
            .listStyle(.sidebar).disabled(model.busy)
            Divider()
            Button {
                model.sheet = .drive
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "cloud.fill").font(.system(size: 20)).foregroundStyle(Color.inkBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Google Drive").font(.system(size: 13, weight: .medium))
                        HStack(spacing: 5) {
                            Circle().fill(model.needsReconnect ? Color.ochre : model.connected ? Color.pine : .secondary).frame(width: 6, height: 6)
                            Text(model.needsReconnect ? "Reconnect" : model.accounts.count > 1 ? "\(model.accounts.count) accounts" : !model.accounts.isEmpty ? "Connected" : "Set up").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }.contentShape(Rectangle()).padding(17)
            }
            .buttonStyle(.plain).disabled(!model.idle || model.demo).help("Google Drive settings")
        }
    }
}

struct PairDetail: View {
    @ObservedObject var model: FylSyncModel
    let job: Job
    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(job.name).font(.system(size: 26, weight: .bold)).lineLimit(1).help(job.name)
                    HStack(spacing: 6) {
                        Text(job.settings.summary(job))
                        if job.comparisonMode != .cached { Text("·  " + job.comparisonMode.title) }
                        Text("·")
                        if let latest = model.latest {
                            Text("Last run \(latest.date.formatted(.relative(presentation: .named)))")
                        } else { Text("Manual only") }
                    }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { model.scanCompatibility() } label: {
                    Label("Compatibility Scan", systemImage: "checklist").labelStyle(.iconOnly)
                }.buttonStyle(FylSyncButtonStyle()).disabled(!model.idle || model.demo)
                    .help("Compatibility Scan — check both folders without copying files")
                Button { model.sheet = .settings } label: {
                    Label("Sync settings", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
                }.buttonStyle(FylSyncButtonStyle()).disabled(!model.idle).help("Sync settings (⇧⌘,)")
                Button { model.compare() } label: { Label("Compare", systemImage: "arrow.clockwise") }
                    .buttonStyle(FylSyncButtonStyle(prominent: model.plan == nil))
                    .disabled(!model.idle).help("Compare folders (⌘R)")
                Button { model.sheet = .confirm } label: {
                    Label(model.plan?.changes.isEmpty == true && model.plan?.initial == true ? "Save comparison…" : "Sync…",
                          systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(FylSyncButtonStyle(prominent: model.plan != nil))
                .disabled(!model.canApply)
                .help(model.demo ? "Sync is disabled in the demo." : "Review all proposed changes before syncing.")
            }
            HStack(spacing: 0) {
                endpoint(left: true)
                Image(systemName: job.settings.arrow)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Color.canvas, in: Circle())
                    .overlay(Circle().strokeBorder(Color.hairline))
                endpoint(left: false)
            }.padding(.vertical, 17).fylsyncPanel()

            if job.isDrive, let warning = model.folderWarning {
                HStack(spacing: 10) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.ochre).font(.callout).lineLimit(3).help(warning)
                    Spacer()
                    Button("Retry") { model.refreshFolder() }.disabled(!model.idle)
                }.padding(11).background(Color.ochre.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if let summary = model.plan?.summary(includeIssues: false) {
                Label(summary, systemImage: "line.3.horizontal.decrease.circle")
                    .font(.callout).foregroundStyle(Color.ochre)
            }
            if let count = model.plan?.issues.count ?? model.compatibilityReport?.issues.count, count > 0, !model.busy {
                HStack {
                    Label("\(count) \(count == 1 ? "issue" : "issues") · Affected paths are skipped on both sides.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.ochre).font(.callout)
                    Spacer()
                    Button("Review Skipped…") {
                        if model.plan != nil { model.reviewIssues() } else { model.sheet = .compatibility }
                    }.disabled(!model.idle)
                }
            }
            if let notice = model.plan?.interruptionNotice {
                HStack(spacing: 13) {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Color.ochre)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Version Vault") { model.openVault() }
                        .disabled(model.demo || !model.idle)
                }.padding(12).background(Color.ochre.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if let work = model.work {
                WorkProgress(model: model, status: work)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).fylsyncPanel()
            } else if let error = model.error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(Color.ochre)
                    Text("Check this pair").font(.title2.bold())
                    ViewThatFits(in: .vertical) {
                        Text(error).textSelection(.enabled)
                        ScrollView { Text(error).textSelection(.enabled) }
                    }
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 545)
                    Button("Dismiss") { model.error = nil }
                }.padding(25).frame(maxWidth: .infinity, maxHeight: .infinity).fylsyncPanel()
            } else if let plan = model.plan, !plan.changes.isEmpty {
                PreviewList(model: model, plan: plan)
            } else {
                quietState.frame(maxWidth: .infinity, maxHeight: .infinity).fylsyncPanel()
            }
        }
        .padding(.horizontal, 27).padding(.top, 12).padding(.bottom, 23)
    }

    private func endpoint(left: Bool) -> some View {
        let drive = !left && job.isDrive
        let path = left ? job.local : model.endpointName(job)
        let title = left ? job.leftTitle : job.rightTitle
        let count = left ? model.plan?.leftCount : model.plan?.rightCount
        let tint: Color = left ? .iris : .inkBlue
        return HStack(spacing: 13) {
            Image(systemName: left ? "laptopcomputer" : drive ? "cloud" : "folder")
                .font(.system(size: 21, weight: .medium)).foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(tint.opacity(0.095), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    if let count { Text("·  \(count) files").foregroundStyle(.secondary).font(.callout) }
                    if drive && model.checkingFolder {
                        ProgressView().controlSize(.mini).accessibilityLabel("Checking folder name")
                    } else if drive && model.driveTitle != nil && (!model.connected || model.folderWarning != nil) {
                        Text("Cached").font(.caption).foregroundStyle(Color.ochre)
                    }
                }
                if drive, let account = model.login(job.driveAccountID) {
                    Text(account.title).font(.caption).foregroundStyle(.secondary).truncationMode(.middle).help(account.title)
                }
                FolderLink(pair: job, left: left, path: path, demo: model.demo)
                    .font(.callout)
            }.lineLimit(1)
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity).padding(.horizontal, 19)
    }

    private var quietState: some View {
        let save = model.plan?.initial == true && model.plan?.canCommit == true
        let ready = model.plan != nil || model.completed != nil
        let login = job.isDrive && (!model.connected || model.needsReconnect)
        let interrupted = model.plan?.interrupted == true
        let partial = model.plan?.isPartial == true || model.completed?.partial == true
        let metadata = model.plan?.fastMatches.isEmpty == false
        let title = model.completed?.title ?? (interrupted ? "Check the current files" : partial ? "No changes under these rules" :
            metadata ? "No differences found in Fast mode" :
            ready ? "Tracked files match" : login ? "Google Drive sync paused" : "Ready to compare")
        let detail = model.completed?.details ?? (interrupted ? "Check for missing files before saving this comparison." :
            (model.plan?.issues.isEmpty == false) ? "Review the skipped paths above. Only compatible files participate in the comparison." :
            partial ? "Some differences are outside your current sync rules. Review Sync Settings before continuing." :
            metadata ? "Some matches use size and modification time only. Choose Full content in Sync Settings to verify them." :
            save ? "Save this comparison to track edits and deletions next time." :
            ready ? "All tracked files match. No changes are needed." :
            login ? (job.driveAccountID == nil ? "Confirm the Google account for this folder pair." : "Reconnect the original Google account for this pair. Other accounts can’t be used in its place.") :
            "Finish syncing on your other Mac first. Compare to see what will change in each folder.")
        return VStack(spacing: 13) {
            Image(systemName: interrupted ? "clock.badge.exclamationmark" : ready ? "checkmark.circle" : login ? "cloud" : "doc.text.magnifyingglass")
                .font(.system(size: 38, weight: .regular)).foregroundStyle(interrupted ? Color.ochre : ready ? Color.pine : Color.inkBlue)
            Text(title).font(.title2.bold())
            Text(detail).lineSpacing(3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
            if let warning = model.completed?.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ochre).textSelection(.enabled).frame(maxWidth: 520)
            }
            if login {
                Button("Connect Google Drive…") { model.sheet = .drive }
                    .buttonStyle(FylSyncButtonStyle(prominent: true))
            }
            if let plan = model.plan, let warning = ReviewCounts(plan, [:]).warning(plan) {
                Text(warning).foregroundStyle(Color.ochre)
            }
        }.padding()
    }
}

struct WorkProgress: View {
    @ObservedObject var model: FylSyncModel
    let status: WorkStatus
    var body: some View {
        VStack(spacing: 13) {
            Text(status.stopping ? "Stopping safely…" : status.operation).font(.headline)
            if let scan = status.scan, let job = model.job {
                ComparisonReadout(stats: scan, job: job)
            } else if let stats = status.statistics, stats.total > 0 || stats.fileTotal > 0 {
                TransferReadout(stats: stats)
            } else if status.total > 0 {
                ProgressView(value: Double(max(0, min(status.completed, status.total))), total: Double(status.total))
                Text("\(status.completed) of \(status.total)").font(.caption).monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
            }
            if status.scan == nil {
                Text(status.detail).lineLimit(3).truncationMode(.middle).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Cancel") { model.cancel() }.disabled(status.stopping)
        }.frame(maxWidth: status.statistics == nil && status.scan == nil ? 420 : 580).padding()
    }
}

struct ComparisonReadout: View {
    let stats: ScanStats
    let job: Job
    private var stage: String {
        switch stats.stage {
        case .preparing: return "Opening folders…"
        case .listing: return "Scanning folders"
        case .hashing: return "Calculating checksums"
        case .checking: return "Checking file information"
        case .comparing: return "Comparing paths"
        case .finishing: return stats.verifying ? "Saving sync history" : "Preparing results"
        case .complete: return stats.verifying ? "Verification complete" : "Comparison complete"
        }
    }

    var body: some View {
        let speed = TransferStats(bytesPerSecond: stats.rate, remainingSeconds: stats.remaining)
        let side = stats.side == .left ? job.leftTitle : job.rightTitle
        VStack(spacing: 12) {
            HStack {
                Text(stage).fontWeight(.medium)
                if stats.stage != .complete {
                    Text(stats.verifying ? "· Verification" : "· " + job.comparisonMode.title).foregroundStyle(.secondary)
                }
                Spacer()
                if stats.stage == .complete {
                    Text("100%")
                } else if let fraction = stats.fraction {
                    Text("Est. \(Int(fraction * 100))% overall").monospacedDigit()
                } else {
                    Text("Estimating…").foregroundStyle(.secondary)
                }
            }
            ProgressView(value: stats.fraction, total: 1)
                .progressViewStyle(.linear).tint(Color.inkBlue)
                .accessibilityLabel(stage)
            HStack {
                if let total = stats.expectedFiles {
                    Text("\(stats.files) of about \(total) files scanned")
                } else {
                    Text("\(stats.files) files scanned")
                }
                Spacer()
                Text(fileSize(stats.bytes))
            }.monospacedDigit()
            if stats.stage == .listing {
                HStack {
                    Text("\(Int(stats.filesPerSecond)) files/s")
                    Spacer()
                    if let seconds = stats.listingRemaining {
                        let eta = TransferStats(remainingSeconds: seconds)
                        Text("About \(eta.remainingLabel) left to scan")
                    } else if stats.expectedFiles == nil {
                        Text("Counting files…")
                    }
                }.foregroundStyle(.secondary).monospacedDigit()
            } else if stats.stage == .comparing {
                Text("\(stats.compared) of \(stats.paths) paths compared").monospacedDigit()
            }
            if stats.hashing {
                HStack {
                    Text("Read \(fileSize(stats.read)) of \(fileSize(stats.toRead))")
                    Spacer()
                    Text(speed.rateLabel)
                    Spacer()
                    Text(stats.remaining == nil ? "Estimating…" : "\(speed.remainingLabel) left to hash")
                }.monospacedDigit()
                ProgressView(value: Double(min(stats.read, stats.toRead)), total: Double(max(1, stats.toRead)))
                    .progressViewStyle(.linear).controlSize(.small)
                    .accessibilityLabel("Checksum bytes read")
            }
            if !stats.file.isEmpty && (stats.stage == .listing || stats.stage == .hashing) {
                HStack {
                    Text(side).fontWeight(.medium)
                    Text(finderPath(stats.file)).truncationMode(.middle).lineLimit(1).help(finderPath(stats.file))
                    Spacer(minLength: 0)
                }
            }
            if stats.toCheck > 0 || stats.cached > 0 || stats.matched > 0 {
                HStack {
                    if stats.toCheck > 0 { Text("\(stats.checked) of \(stats.toCheck) hashed") }
                    if stats.cached > 0 { Text("\(stats.cached) cached") }
                    if stats.matched > 0 { Text("\(stats.matched / 2) metadata matches") }
                }.font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(16).fylsyncPanel()
    }
}

struct TransferReadout: View {
    let stats: TransferStats
    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 12) {
                metric("Transferred", fileSize(stats.transferred) + " of " + fileSize(stats.total))
                Divider().frame(height: 34)
                metric("Average speed", stats.rateLabel)
                Divider().frame(height: 34)
                metric("Estimated transfer time left", stats.remainingLabel)
            }
            progress(stats.transferred, stats.total).tint(Color.inkBlue)
            HStack {
                Text(stats.activeFiles > 1 ? "\(stats.phase) · \(stats.activeFiles) files" : stats.phase).fontWeight(.medium)
                Text(finderPath(stats.file)).truncationMode(.middle).help(finderPath(stats.file))
                Spacer(minLength: 4)
                Text(fileSize(stats.fileBytes) + " of " + fileSize(stats.fileTotal))
                    .monospacedDigit().fixedSize()
            }.lineLimit(1).font(.callout).foregroundStyle(.secondary)
            progress(stats.fileBytes, stats.fileTotal).tint(Color.iris).controlSize(.small)
        }.padding(.vertical, 5)
    }

    private func progress(_ value: Int64, _ total: Int64) -> some View {
        ProgressView(value: Double(max(0, min(value, total))), total: Double(max(total, 1)))
    }
    private func metric(_ name: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(name).font(.callout).foregroundStyle(.secondary)
            Text(value).monospacedDigit().font(.headline).lineLimit(1).minimumScaleFactor(0.85)
        }.frame(maxWidth: .infinity)
    }
}
