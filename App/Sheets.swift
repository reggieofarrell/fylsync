import SwiftUI
import UniformTypeIdentifiers

struct PairEditor: View {
    @ObservedObject var model: FylSyncModel
    var editing: Job?
    @State private var name = ""
    @State private var local = ""
    @State private var second = ""
    @State private var remote = ""
    @State private var chosen: DriveChoice?
    @State private var browsing = false
    @State private var volumeReview: VolumeReview?
    @State private var pasting = false
    @StateObject private var validator = FolderBrowser()
    @State private var accountID: String?
    private var pasteMode: Bool { pasting || model.accounts.isEmpty }
    private var verified: DriveChoice? {
        if !pasteMode { return chosen }
        return validator.verifiedInput == drivePath ? validator.checked : nil
    }
    private var canSaveDrive: Bool {
        if model.accounts.isEmpty { return (try? DriveFolder(drivePath)) != nil }
        return model.login(accountID) != nil && verified != nil
    }
    @State private var drive = true
    @State private var vaultMode: VaultMode = .protect
    @State private var issue: String?
    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var drivePath: String { remote.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text(editing == nil ? "New folder pair" : "Rename folder pair").font(.title2.bold())
            VStack(alignment: .leading, spacing: 7) {
                Text("Name").font(.headline)
                TextField("Studio projects", text: $name).controlSize(.large)
            }
            if editing == nil {
                Picker("Pair with", selection: $drive) {
                    Label("Google Drive", systemImage: "cloud").tag(true)
                    Label("Another folder", systemImage: "folder").tag(false)
                }.pickerStyle(.segmented).labelsHidden().onChange(of: drive) { issue = nil }
                folder(drive ? "This Mac" : "Left folder", path: $local)
                if drive {
                    if !model.accounts.isEmpty {
                        Picker("Google account", selection: $accountID) {
                            ForEach(model.accounts) { Text($0.title).tag(Optional($0.id)) }
                        }
                    }
                    driveField
                } else {
                    folder("Right folder", path: $second)
                }
                Divider()
                Picker("Version Vault", selection: $vaultMode) {
                    ForEach(VaultMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if vaultMode == .off {
                    Text("No new versions after successful syncs. Temporary disk space is still required.")
                        .font(.callout).foregroundStyle(Color.ochre)
                }
                Label("Close files and keep a backup. FylSync copies file contents only. Two-way sync can replace or delete files on either side. Leave space on this Mac for recovery copies and temporary files.",
                      systemImage: "arrow.left.arrow.right").foregroundStyle(.secondary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                if drive {
                    Label("To resume a large Drive transfer, compare, review and sync again on this Mac. FylSync never resumes in the background.",
                          systemImage: "arrow.clockwise").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let issue { Text(issue).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Save Pair" : "Rename") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleanName.isEmpty || (editing == nil && (local.isEmpty || (drive ? !canSaveDrive : second.isEmpty))))
            }
        }.padding(25).frame(width: 494)
        .onAppear {
            name = editing?.name ?? ""
            accountID = model.login(model.job?.driveAccountID)?.id ?? model.accounts.first?.id
        }
        .onChange(of: accountID, initial: true) {
            validator.useAccount(accountID)
            chosen = nil
            remote = ""
            issue = nil
        }
        .onDisappear { validator.stop() }
        .sheet(item: $volumeReview) { review in
            WholeDriveWarning(job: review.job, comparing: false, cancel: { volumeReview = nil }) {
                volumeReview = nil
                do {
                    let pair = try review.confirmed()
                    model.addOrRename(pair, chosen: drive ? verified : nil)
                } catch { issue = error.localizedDescription }
            }
        }
        .sheet(isPresented:$browsing) {
            DrivePicker(browser: FolderBrowser(accountID: accountID)) { selected in
                chosen = selected
                pasting = false
                remote = ""
                issue = nil
                if cleanName.isEmpty { name = selected.name }
            }
        }
    }

    private var driveField: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Google Drive folder").font(.headline)
            if pasteMode {
                HStack {
                    TextField("Paste a Drive folder link or ID",text:$remote)
                        .controlSize(.large).onChange(of:remote) {
                            issue = nil
                            if accountID != nil { validator.check(drivePath,delay:0.35) }
                        }
                    if accountID != nil {
                        Button("Choose…") { validator.stop(); pasting = false; browsing = true }
                    }
                }
                if model.accounts.isEmpty {
                    Text("Save a link now. Connect Google Drive and confirm the account before comparing.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if validator.busy {
                    HStack { ProgressView().controlSize(.small); Text("Checking folder…") }.font(.callout)
                } else if let verified {
                    Label(verified.name,systemImage:"checkmark.circle").foregroundStyle(Color.pine)
                        .lineLimit(1).truncationMode(.middle)
                } else if let error = validator.error {
                    HStack {
                        Text(error).foregroundStyle(Color.danger).lineLimit(3).help(error)
                        Spacer()
                        Button("Retry") { validator.check(drivePath) }
                    }.font(.callout)
                }
            } else {
                HStack {
                    Image(systemName:"cloud").foregroundStyle(Color.inkBlue)
                    Text(chosen?.name ?? "Choose a folder in Drive").lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(chosen == nil ? Color.secondary : Color.primary)
                    Spacer()
                    Button("Choose…") { browsing = true }
                }
                Button("Paste folder link…") {
                    pasting = true
                    if !drivePath.isEmpty { validator.check(drivePath) }
                }.buttonStyle(.link).font(.callout)
            }
        }
    }

    private func folder(_ label: String, path: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.headline)
            HStack {
                Image(systemName: "folder").foregroundStyle(Color.inkBlue)
                Text(path.wrappedValue.isEmpty ? "Choose a folder" : finderPath(path.wrappedValue))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(finderPath(path.wrappedValue))
                Spacer()
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = "Choose"
                    if panel.runModal() == .OK, let url = panel.url {
                        path.wrappedValue = url.path
                        if cleanName.isEmpty { name = url.lastPathComponent }
                        issue = nil
                    }
                }
            }
        }
    }

    private func save() {
        do {
            guard !model.jobs.contains(where: { $0.id != editing?.id && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }) else {
                throw FylSyncError("Choose a name that distinguishes this pair from your other pairs.")
            }
            if var editing { editing.name = cleanName; model.addOrRename(editing); return }
            guard !drive || canSaveDrive else { return }
            let other = drive ? (verified?.link ?? drivePath) : second
            if drive {
                let id = try GoogleDrive.folderID(from: other)
                if model.jobs.contains(where: { $0.isDrive && $0.local == local && (try? GoogleDrive.folderID(from: $0.remote)) == id }) {
                    throw FylSyncError("This pair already exists.")
                }
            } else {
                let a = local.lowercased(), b = second.lowercased()
                if a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") {
                    throw FylSyncError("Choose separate folders. Neither can contain the other.")
                }
                if model.jobs.contains(where: { !$0.isDrive && Set([$0.local, $0.remote]) == Set([local, other]) }) {
                    throw FylSyncError("This pair already exists.")
                }
            }
            let pair = Job(name: cleanName, local: local, remote: other, isDrive: drive,
                           settings: SyncSettings(vaultMode: vaultMode), driveAccountID: drive ? accountID : nil)
            try SyncService.checkSeparation(model.jobs + [pair])
            if !pair.wholeDrives.isEmpty {
                volumeReview = try VolumeReview(pair)
                return
            }
            for path in pair.diskPaths { _ = try safeRoot(path) }
            model.addOrRename(pair, chosen: drive ? verified : nil)
        } catch {
            issue = error.localizedDescription
        }
    }
}

struct WholeDriveWarning: View {
    let job: Job
    let comparing: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(job.wholeDrives.count == 1 ? "Use an entire external drive?" : "Use both entire drives?",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.title2.bold()).foregroundStyle(Color.ochre)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(job.diskPaths, id: \.self) { path in
                    Label(finderPath(path), systemImage: volumeSlot(path) ? "externaldrive" : "folder")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if job.isDrive { Label("Google Drive", systemImage: "cloud") }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).fylsyncPanel()
            Text("Whole-drive sync can include hidden files across every folder. Built-in exclusions still apply. Sync can replace or delete files.")
            Text("FylSync starts with its own history. Review one-sided files carefully if you used another sync app. A missing file may be copied back.")
            Text("FylSync will remember these locations for this pair and check their identities before syncing. Confirming won’t transfer files.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(comparing ? "Continue to Compare" : "Save Pair", action: confirm)
                    .buttonStyle(.borderedProminent)
            }
        }.fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 485)
    }
}

struct DriveSettings: View {
    @ObservedObject var model: FylSyncModel
    @State private var setup: PersonalSetup = .create
    init(model: FylSyncModel) {
        self.model = model
    }
    #if FYLSYNC_LAYOUT_TESTS
    init(preview model: FylSyncModel) {
        self.model = model
        _expanded = State(initialValue: true)
        _advanced = State(initialValue: true)
        _secondAccount = State(initialValue: true)
    }
    #endif
    @State private var bind = false
    @State private var remove = false
    @State private var expanded = false
    @StateObject private var diagnosticFolder = FolderBrowser()
    @State private var folderInput = ""
    @State private var target: DriveTestTarget?
    @State private var confirming = false
    @State private var advanced = false
    @State private var secondAccount = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Google Drive", systemImage: "cloud").font(.title2.bold())
            if let work = model.work {
                WorkProgress(model: model, status: work)
            } else if model.accounts.isEmpty || model.addingAccount {
                if model.hasLegacy { recover }
                PersonalSetupView(model: model, step: $setup) {
                    setup = .create
                    model.addingAccount = false
                    if model.accounts.isEmpty { model.sheet = nil }
                }
            } else {
                HStack {
                    Picker("Account", selection: $model.managedID) {
                        ForEach(model.accounts) { Text($0.title).tag(Optional($0.id)) }
                    }
                    Button("Add Account…") { resetTest(); setup = .create; model.driveError = nil; model.addingAccount = true }
                }
                if model.hasLegacy { recover }
                accountHeader
                if let pair = model.job, pair.isDrive && !model.connected {
                    if pair.driveAccountID == nil {
                        Button("Use this account for “" + pair.name + "”…") { bind = true }
                            .disabled(model.managedExpired)
                    } else {
                        Text("“" + pair.name + "” is paused. Add its original Google account to resume.").foregroundStyle(Color.ochre)
                    }
                }
                if model.managedExpired {
                    Label("Access expired or was revoked. Reconnect to continue.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.ochre)
                } else {
                    Divider()
                    driveTest
                }
                if let error = model.driveError { Text(error).foregroundStyle(Color.danger) }
                HStack {
                    Button("Disconnect…", role: .destructive) { remove = true }
                    Button("Reconnect…") { resetTest(); model.drive(.reconnect) }
                    Spacer()
                    Button("Done") { model.sheet = nil }.keyboardShortcut(.defaultAction)
                }
            }
        }.fixedSize(horizontal: false, vertical: true).padding(23).frame(width: 540)
        .task(id: model.managedID) {
            diagnosticFolder.useAccount(model.managedID)
            await model.loadDriveAccount()
        }
        .onChange(of: model.managedID) { resetTest(); model.driveError = nil }
        .onAppear { if !model.demo { model.chooseManagedAccount(); model.driveError = nil; resetTest() } }
        .onDisappear { resetTest(); model.addingAccount = false }
        .alert("Confirm Google account", isPresented: $bind) {
            Button("Cancel", role: .cancel) {}
            Button("Use Account") {
                if let id = model.managedID, let pair = model.job { model.bindAccount(id, to: pair) }
            }
        } message: {
            Text("Use " + (model.login(model.managedID)?.title ?? "") + " for “" + (model.job?.name ?? "") + "”? There’s no confirmed account in its sync history.")
        }
        .interactiveDismissDisabled(model.busy)
        .alert("Disconnect \(model.login(model.managedID)?.title ?? "this account") on this Mac?", isPresented: $remove) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) { resetTest(); model.drive(nil) }
        } message: { Text("Pairs using this account will pause. Other accounts and saved history stay in place.") }
    }

    private var recover: some View {
        Button("Reconnect previous Keychain sign-in…") { resetTest(); model.drive(.reconnect, legacy: true) }
    }

    private var accountHeader: some View {
        HStack(spacing: 12) {
            if let photo = model.driveAccount?.photo, let image = NSImage(data: photo) {
                Image(nsImage: image).resizable().scaledToFill().frame(width: 42, height: 42).clipShape(Circle())
            } else {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 38)).foregroundStyle(Color.inkBlue)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.driveAccount?.name ?? "Saved Google account").font(.headline)
                Text(model.driveAccount?.email ?? model.login(model.managedID)?.title ?? "Sign-in saved on this Mac").foregroundStyle(.secondary)
            }.lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }

    private func resetTest() {
        diagnosticFolder.stop()
        folderInput = ""
        target = nil
        expanded = false
        confirming = false
        advanced = false
        secondAccount = false
        model.driveTestResult = nil
    }

    private var driveTest: some View {
        DisclosureGroup("Test connection…", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Create a separate, empty folder in My Drive, outside every project. Paste its link or ID here.")
                    .font(.callout).foregroundStyle(.secondary)
                Picker("Test type", selection: $advanced) {
                    Text("Basic connection").tag(false)
                    Text("Resume & rename").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
                    .onChange(of: advanced) {
                        diagnosticFolder.stop()
                        target = nil
                        folderInput = ""
                        secondAccount = false
                        model.driveTestResult = nil
                    }
                if advanced {
                    Text("With Personal mode, leave this off. Only the client’s creator can sign in.")
                        .font(.callout).foregroundStyle(.secondary)
                    Toggle("Second account · sign in for this test only", isOn: $secondAccount)
                        .onChange(of: secondAccount) {
                            diagnosticFolder.stop()
                            target = nil
                            model.driveTestResult = nil
                        }
                    if secondAccount {
                        Text("Share the empty folder with both accounts. This asks for full Drive access on the second account.")
                            .font(.callout).foregroundStyle(Color.ochre)
                    }
                }
                HStack {
                    TextField("Empty test folder link or ID", text: $folderInput)
                        .onChange(of: folderInput) {
                            diagnosticFolder.stop()
                            target = nil
                            model.driveTestResult = nil
                        }
                    Button("Review Test…") {
                        guard let proposed = model.prepareDriveTest(folderInput, advanced: advanced, secondAccount: secondAccount) else { return }
                        diagnosticFolder.check(folderInput) { choice in
                            guard choice.id == proposed.id else { return }
                            target = proposed
                            confirming = true
                        }
                    }
                    .disabled(model.demo || diagnosticFolder.busy || folderInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if diagnosticFolder.busy {
                    ProgressView("Checking test folder…").controlSize(.small)
                } else if let issue = diagnosticFolder.error {
                    Text(issue).font(.callout).foregroundStyle(Color.danger)
                }
                if let result = model.driveTestResult {
                    ViewThatFits(in: .vertical) {
                        status(result).fixedSize(horizontal: false, vertical: true)
                        ScrollView { status(result).fixedSize(horizontal: false, vertical: true) }
                    }.frame(maxHeight: secondAccount ? 69 : 92)
                }
            }.padding(.top, 6)
        }
        .alert(advanced ? "Test resumable transfers and rename?" : "Run the Google Drive test?", isPresented: $confirming, presenting: target) { folder in
            Button("Cancel", role: .cancel) { target = nil }
            Button(folder.secondAccount ? "Sign In and Test" : folder.advanced ? "Run Transfer Test" : "Run Test") {
                model.runConfirmedDriveTest(folder)
                target = nil
            }
        } message: { folder in
            let description = folder.advanced
                ? "FylSync will create one synthetic file (8 MiB + 773 bytes), interrupt and resume its upload and download, test conditional replacement during an upload and rejection of an outdated final chunk, and rename the file."
                : "FylSync will create one uniquely named temporary file, test upload and download, and check that Drive rejects updates and Trash requests based on an old version."
            let account = folder.secondAccount
                ? "FylSync will ask for full Drive access to a second account for this test. Sign in with a different account that can edit the test folder. FylSync keeps that token in memory only and leaves your main connection unchanged.\n\n"
                : ""
            Text("\(account)Use a dedicated empty folder in My Drive outside all projects.\n\nFolder  \(diagnosticFolder.checked?.name ?? "Google Drive")\n\n\(description) On success FylSync moves only that file to Drive Trash. If the test fails or stops, the file may remain in the folder or Trash.")
        }
    }

    private func status(_ result: DriveTestResult) -> some View {
        Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.callout).foregroundStyle(result.succeeded ? Color.pine : Color.danger)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HistoryView: View {
    @ObservedObject var model: FylSyncModel
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Sync history").font(.title2.bold())
            Text(model.job?.name ?? "").lineLimit(1).foregroundStyle(.secondary)
            if model.records.isEmpty {
                ContentUnavailableView("No syncs yet", systemImage: "clock.arrow.circlepath")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.records) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.success ? Color.pine : .ochre)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).font(.headline)
                                    Text(item.date.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary)
                                    Text(item.details).textSelection(.enabled)
                                    if let warning = item.warning {
                                        Text(warning).foregroundStyle(Color.ochre).textSelection(.enabled)
                                    }
                                }
                                Spacer()
                                if item.vault != nil {
                                    Button("Show in Finder") { model.showVault(item) }.disabled(model.demo)
                                }
                            }.padding(14)
                            Divider()
                        }
                    }
                }.fylsyncPanel()
            }
            HStack {
                Button("Open Version Vault") { model.openVault() }
                Spacer()
                Button("Done") { model.sheet = nil }.keyboardShortcut(.defaultAction)
            }
        }.padding(25).frame(width: 570, height: 455)
    }
}

struct Confirmation: View {
    @ObservedObject var model: FylSyncModel
    let plan: Plan
    @State private var consent = ReviewConsent()
    private var saving: Bool { plan.changes.isEmpty }

    var body: some View {
        let counts = ReviewCounts(plan, model.resolutions)
        VStack(alignment: .leading, spacing: 11) {
            Text(saving ? "Save this comparison?" : "Sync \(counts.selected) of \(plan.changes.count) changes?")
                .font(.title2.bold())
            if let summary = plan.skippedSummary {
                Text(summary).foregroundStyle(Color.ochre).font(.callout).lineLimit(2)
            }
            if let warning = plan.interruptionNotice {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ochre).fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .vertical) {
                summary(counts).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    summary(counts).fixedSize(horizontal: false, vertical: true).padding(.trailing, 12)
                }.scrollIndicators(.visible)
            }
            Divider()
            if model.fileUse.needsReview {
                FileUsePanel(report: model.fileUse)
            }
            if plan.interrupted {
                Toggle("I checked both folders and the recovery copies.", isOn: $consent.reviewedRecovery)
            }
            if plan.job.settings.hasLimits {
                Toggle("Move verified runs beyond \(plan.job.settings.vaultLimits) to Trash.", isOn: $consent.reviewedRetention)
            }
            if counts.needsConfirmation {
                Toggle("I reviewed the replacements (\(counts.replaces)) and deletions (\(counts.deletes)).", isOn: $consent.reviewedReplacements)
            }
            HStack {
                FileUseControls(model: model)
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(saving ? "Save Comparison" : model.fileUse.needsReview ? "Sync Anyway" : "Sync Selected") {
                    model.apply(consent, allowing: model.fileUse)
                }.buttonStyle(.borderedProminent)
                    .disabled(model.checkingUse || !consent.permits(plan, counts: counts))
            }
        }.padding(22).frame(width: 540).frame(maxHeight: model.fileUse.needsReview ? 640 : 526)
        .onAppear { if !model.fileUse.needsReview { model.checkFileUse() } }
    }

    private func summary(_ counts: ReviewCounts) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 6) {
                Text(plan.job.name + " · " + plan.job.settings.summary(plan.job)).font(.headline).lineLimit(1)
                FolderLink(pair: plan.job, left: true, path: plan.job.local, demo: model.demo)
                if let account = model.login(plan.job.driveAccountID) {
                    Text(account.title).font(.callout).foregroundStyle(.secondary)
                }
                FolderLink(pair: plan.job, left: false, path: model.endpointName(plan.job), demo: model.demo)
            }.foregroundStyle(.secondary)
            if !plan.issues.isEmpty {
                Label("Skipped paths stay untouched on both sides (\(plan.issues.count) compatibility \(plan.issues.count == 1 ? "issue" : "issues")).",
                      systemImage: "exclamationmark.triangle").foregroundStyle(Color.ochre)
            }
            if let warning = counts.warning(plan) {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.ochre)
            }
            if saving {
                Text("FylSync will remember matching files to identify future edits and deletions. Skipped differences stay untouched.")
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 15, verticalSpacing: 9) {
                    GridRow {
                        Text("Destination").gridColumnAlignment(.leading)
                        Text("New files")
                        Text("Replace")
                        Text("Delete")
                        Text("Write size")
                    }.font(.callout).foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    line(plan.job.leftTitle, counts.toLeft - counts.replaceLeft + counts.keepBoth, counts.replaceLeft, counts.deleteLeft, counts.leftSize)
                    line(plan.job.rightTitle, counts.toRight - counts.replaceRight + counts.keepBoth, counts.replaceRight, counts.deleteRight, counts.rightSize)
                }.monospacedDigit().padding(12).frame(maxWidth: .infinity).fylsyncPanel()
                if counts.moves > 0 {
                    Label("Moves · \(counts.moveLeft) on left · \(counts.moveRight) on right. Both paths move together.", systemImage: "arrow.turn.up.right")
                        .foregroundStyle(Color.pine)
                }
                if counts.keepBoth > 0 {
                    Text("Keep both (\(counts.keepBoth)) saves the right version with a new name in both folders. The left version takes the original name.")
                }
                Text("All checked changes are included, even those hidden by filters. Write size covers new and replaced files. Allow space for temporary copies.")
                    .foregroundStyle(.secondary)
                if plan.job.settings.historyMode == .off {
                    Label("Version Vault is off. This sync won’t leave new recovery copies after verification.", systemImage: "archivebox")
                        .font(.callout).foregroundStyle(Color.ochre)
                }
            }
            if !saving {
                Text("Keep these files closed on both Macs until the sync finishes.")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ title: String, _ new: Int, _ replace: Int, _ delete: Int, _ size: WriteSize) -> some View {
        GridRow {
            Text(title).fontWeight(.medium)
            Text("\(new)")
            Text("\(replace)").foregroundStyle(replace > 0 ? Color.ochre : .secondary)
            Text("\(delete)").foregroundStyle(delete > 0 ? Color.danger : .secondary)
            Text(size.label).lineLimit(1).help(size.bytes.map { "\($0) bytes" } ?? "Total size unavailable")
        }
    }
}
