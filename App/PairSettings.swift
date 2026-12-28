import SwiftUI

struct PairSettingsView: View {
    enum Section: String, CaseIterable {
        case rules = "Sync rules", comparison = "Comparison", exclusions = "Filters", vault = "Version vault"
    }
    @ObservedObject var model: FylSyncModel
    let job: Job
    @State private var section: Section
    @State private var draft: SyncSettings
    @State private var filters: FilterDraft
    @State private var match = FilterDraft.Match.path
    @State private var pickRight = false
    @State private var showBuiltIns = false
    @State private var pickerFeedback: (target: FilterDraft.Target, count: Int)?
    @State private var runs: String
    @State private var age: String
    @State private var size: String
    @State private var mode: VaultMode
    @State private var usage: String = "Checking…"
    @State private var accepted = false
    @State private var issue: String?

    init(model: FylSyncModel, job: Job, section: Section = .rules) {
        self.model = model
        self.job = job
        let settings = job.settings
        _section = State(initialValue: section)
        _draft = State(initialValue: settings)
        _filters = State(initialValue: FilterDraft(settings))
        _runs = State(initialValue: settings.keepRuns.map(String.init) ?? "")
        _age = State(initialValue: settings.keepDays.map(String.init) ?? "")
        _size = State(initialValue: settings.maxVaultBytes.map { String(Double($0) / 1e9) } ?? "")
        _mode = State(initialValue: settings.historyMode)
    }

    private var changedRetention: Bool {
        mode != .off && (!age.isEmpty || !runs.isEmpty || !size.isEmpty) &&
        (Int(runs) != job.settings.keepRuns || Int(age) != job.settings.keepDays ||
         Double(size.replacingOccurrences(of: ",", with: ".")) != job.settings.maxVaultBytes.map { Double($0) / 1e9 } ||
         job.settings.historyMode == .off || draft.vaultLocation != job.settings.vaultLocation)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Image(systemName: "slider.horizontal.3").foregroundStyle(Color.inkBlue)
                Text("Sync settings").font(.title2.bold())
                Spacer()
                Text(job.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Picker("Settings", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch section {
                    case .rules: rules
                    case .comparison: comparison
                    case .exclusions: exclusions
                    case .vault: vault
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }.fylsyncPanel()
            if let issue {
                Text(issue).foregroundStyle(Color.danger).lineLimit(3).help(issue)
            }
            HStack {
                Text(model.demo ? "Demo settings won’t be saved." : "Saving clears the current preview.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Save Settings") { save() }.buttonStyle(.borderedProminent)
                    .disabled(model.demo)
            }
        }
        .frame(width: 540, height: 550).padding(22)
        .onChange(of: section) { issue = nil }
        .onChange(of: [runs, age, size, mode.rawValue, draft.vaultLocation?.path ?? ""]) {
            accepted = false
            issue = nil
        }
    }

    private var comparison: some View {
        let modes: [ComparisonMode] = job.isDrive ? [.cached, .full] : [.fast, .cached, .full]
        return Group {
            Text("Compare files").font(.headline)
            Picker("Comparison method", selection: Binding(
                get: { modes.contains(draft.comparisonMode) ? draft.comparisonMode : .cached },
                set: { draft.comparison = $0 == .cached ? nil : $0 })) {
                ForEach(modes, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if !job.isDrive {
                Label("Fast", systemImage: "bolt").font(.headline)
                Text("Skip reading matching local files when their sizes and modification times agree. Check new differences and previously verified versions with checksums.")
                Text("Different contents can share a size and timestamp. Use Full content to check those matches.")
                    .foregroundStyle(Color.ochre)
            }
            Label("Cached checksums · Default", systemImage: "clock.arrow.circlepath").font(.headline)
            Text("Read files once and reuse SHA-256 checksums while file identity, size and timestamps stay unchanged. The first comparison can take longer.")
            Label("Full content", systemImage: "checkmark.shield").font(.headline)
            Text("Read every included local file again and refresh the checksum cache. This takes the most time.")
            if job.isDrive {
                Text("Both methods use Google Drive’s SHA-256 when available. FylSync can download a file to calculate a missing checksum. Fast comparison requires two local folders.")
            }
        }
    }

    private var rules: some View {
        Group {
            Text("Sync mode").font(.headline)
            Picker("Sync mode", selection: $draft.mode) {
                ForEach(SyncMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if draft.mode == .twoWay || draft.mode == .custom {
                Picker("Default conflict action", selection: Binding(
                    get: { draft.defaultConflictAction ?? .keepBoth },
                    set: { draft.defaultConflictAction = $0 == .keepBoth ? nil : $0 })) {
                    Text("Keep both").tag(Resolution.keepBoth)
                    Text("Use \(job.leftTitle)").tag(Resolution.keepLocal)
                    Text("Use \(job.rightTitle)").tag(Resolution.keepRemote)
                }
                Text("Conflicts stay flagged in Compare. You can change each choice before syncing. If one copy is missing, the default is to restore the surviving file.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            switch draft.mode {
            case .twoWay:
                Label("Use changes from both folders", systemImage: "arrow.left.arrow.right")
                    .font(.headline).foregroundStyle(Color.inkBlue)
                Text("FylSync compares each file with the last agreed version. Changes and deletions can travel in either direction. If both copies changed, review the conflict before syncing.")
                    .foregroundStyle(.secondary)
            case .mirror, .update:
                Picker("Direction", selection: $draft.reverse) {
                    Text("\(job.leftTitle) → \(job.rightTitle)").tag(false)
                    Text("\(job.rightTitle) → \(job.leftTitle)").tag(true)
                }.pickerStyle(.radioGroup)
                let target = draft.reverse ? job.leftTitle : job.rightTitle
                if draft.mode == .mirror {
                    Label("Mirror can delete files from \(target).", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(Color.ochre)
                    Text("Copy new and differing files from the source. Remove destination-only files so the destination matches the source.")
                } else {
                    Text("Copy new and differing files to \(target). Files only at the destination stay there.")
                }
                Text("A differing source file can replace a newer destination copy.").foregroundStyle(Color.ochre)
            case .custom:
                Text("Choose an action for each difference. Using an empty side deletes the other copy.")
                    .foregroundStyle(.secondary)
                custom("Only on left", value: $draft.leftOnly, left: "Copy right", right: "Delete left")
                custom("Only on right", value: $draft.rightOnly, left: "Delete right", right: "Copy left")
                custom("Both differ", value: $draft.different, left: "Replace right", right: "Replace left")
                Text("Ask opens a conflict in the preview. Skip leaves that difference untouched.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func custom(_ title: String, value: Binding<CustomRule>, left: String, right: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: value) {
                Text(left).tag(CustomRule.left)
                Text(right).tag(CustomRule.right)
                Text("Ask").tag(CustomRule.ask)
                Text("Skip").tag(CustomRule.skip)
            }.labelsHidden().frame(width: 192)
        }
    }

    private var exclusions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Generate", selection: $match) {
                    ForEach(FilterDraft.Match.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Spacer()
                if !job.isDrive {
                    Picker("Pick from", selection: $pickRight) {
                        Text(job.leftTitle).tag(false)
                        Text(job.rightTitle).tag(true)
                    }.fixedSize()
                }
            }
            filterHeading(.include)
            filterEditor($filters.include, label: "Include patterns")
            Text("Leave blank to include all files. Exclusions take priority.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            filterHeading(.exclude)
            HStack(spacing: 18) {
                Toggle("Analysis files  ·  *.asd", isOn: $filters.analysisFiles)
                Toggle("Backup folders  ·  Backup/", isOn: $filters.backups)
            }
            filterEditor($filters.exclude, label: "Additional exclusion patterns")
            Text("One pattern per line. / starts at the pair root, * matches within a name, ? matches one character and ** spans folders.")
                .font(.callout).foregroundStyle(.secondary)
            if filters.include.contains(":") || filters.exclude.contains(":") {
                Text("A colon in a pattern matches a slash within a Finder name. Use / between folders.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Files outside these filters won’t be copied or deleted.")
                .font(.callout).foregroundStyle(Color.ochre)
            Divider()
            HStack {
                Label("Built-in exclusions", systemImage: "lock").font(.headline)
                Text("Always on").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("View List…") { showBuiltIns = true }
                    .accessibilityLabel("View built-in exclusions")
                    .popover(isPresented: $showBuiltIns) { BuiltInExclusionsView() }
            }
        }
    }

    private func filterHeading(_ target: FilterDraft.Target) -> some View {
        HStack {
            Text(target == .include ? "Include on both sides" : "Exclude on both sides").font(.headline)
            Spacer()
            if let result = pickerFeedback, result.target == target {
                Text(result.count == 0 ? "Already listed" : "Added \(result.count)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Button("Choose…", systemImage: "folder.badge.plus") { choosePatterns(target) }
                .accessibilityLabel(target == .include ? "Choose items to include" : "Choose items to exclude")
                .help(match == .type ? "Choose files to match their extensions anywhere" : "Choose files or folders to generate editable patterns")
        }
    }

    private func filterEditor(_ text: Binding<String>, label: String) -> some View {
        TextEditor(text: Binding(get: { text.wrappedValue }, set: { value in
            pickerFeedback = nil
            text.wrappedValue = value
        }))
            .font(.system(.body, design: .monospaced)).scrollContentBackground(.hidden)
            .padding(6).frame(height: 72).background(Color.canvas, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityLabel(label)
    }

    private func choosePatterns(_ target: FilterDraft.Target) {
        do {
            let root = try FilterDraft.root(for: job, right: pickRight)
            let panel = NSOpenPanel()
            panel.directoryURL = root
            panel.canChooseFiles = true
            panel.canChooseDirectories = match != .type
            panel.canCreateDirectories = false
            panel.allowsMultipleSelection = true
            panel.resolvesAliases = false
            panel.prompt = target == .include ? "Add to Includes" : "Add to Exclusions"
            switch match {
            case .path: panel.message = "Choose files or folders inside \(finderPath(root.lastPathComponent)). Their paths will match on both sides."
            case .name: panel.message = "Choose files or folders inside \(finderPath(root.lastPathComponent)). Their names will match anywhere on both sides."
            case .type: panel.message = "Choose files inside \(finderPath(root.lastPathComponent)). Their extensions will match anywhere on both sides."
            }
            guard panel.runModal() == .OK else { return }
            let added = try filters.add(panel.urls, in: root, match: match, to: target)
            pickerFeedback = (target, added)
            issue = nil
        } catch {
            pickerFeedback = nil
            issue = error.localizedDescription
        }
    }

    private var vault: some View {
        Group {
            Picker("Save versions", selection: $mode) {
                ForEach(VaultMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            Group {
                switch mode {
                case .off:
                    Text("Keep existing versions. Remove temporary copies after each verified sync. Keep the selected disk connected for staging. Interrupted runs stay available in Finder.")
                case .protect:
                    Text("Keep the previous contents of replaced or deleted files. New files and renames use temporary space only.")
                case .full:
                    Text("Keep the originals involved in each sync, including new files and renames. The first sync can save a whole project.")
                }
            }.font(.callout).foregroundStyle(mode == .off ? Color.ochre : .secondary)
            Divider()
            HStack {
                Label("Vault location", systemImage: "externaldrive").font(.headline)
                Spacer()
                if draft.vaultLocation != nil {
                    Button("Use Default") { draft.vaultLocation = nil }
                }
                Button("Choose…") { chooseVault() }.disabled(model.demo)
            }
            let path = draft.vaultLocation?.path ?? SyncService.home.appendingPathComponent("Recovery").path
            Text(finderPath((path as NSString).abbreviatingWithTildeInPath))
                .lineLimit(1).truncationMode(.middle).help(finderPath(path)).textSelection(.enabled)
            Text(usage).font(.callout).foregroundStyle(.secondary)
                .task(id: path) {
                    if model.demo { usage = "Sample vault · 1.2 GB on disk"; return }
                    var sample = job
                    sample.settings.vaultLocation = draft.vaultLocation
                    let target = sample
                    usage = "Checking…"
                    let scan = Task.detached {
                        // Read-only estimate. Avoid blocking a new Compare when the sheet closes.
                        try? Retention.catalog(target, progress: { _,_,_ in }, cancelled: { Task.isCancelled })
                    }
                    let result = await withTaskCancellationHandler {
                        await scan.value
                    } onCancel: {
                        scan.cancel()
                    }
                    guard !Task.isCancelled else { return }
                    usage = result.map { ($0.incomplete ? "At least " : "") + fileSize($0.allocated) + " on disk · " + fileSize($0.bytes) + " verified" } ?? "Usage unavailable. Check the selected disk."
                }
            if draft.vaultLocation != job.settings.vaultLocation {
                Text("Previous copies stay at their current location. Select it again to browse them. Keep the new folder private and connected during sync.")
                    .font(.callout).foregroundStyle(Color.ochre)
            }
            if mode != .off {
                Divider()
                Text("History limits").font(.headline)
                HStack(spacing: 12) {
                    field("Verified runs", value: $runs)
                    field("Age in days", value: $age)
                    field("Size in GB", value: $size)
                }
                Text("Leave blank for unlimited. Each run is one set of versions. After verification, whole runs exceeding any limit move to Trash, oldest first. Even the latest run goes to Trash if it exceeds the size limit.")
                    .font(.callout).foregroundStyle(.secondary)
                if changedRetention {
                    Toggle("Allow runs beyond these limits to move to Trash.", isOn: $accepted)
                }
            }
        }
    }

    private func field(_ name: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.callout)
            TextField(name, text: value, prompt: Text("Unlimited")).labelsHidden()
        }
    }

    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Folder"
        panel.message = "Choose a private folder outside your synced folders. FylSync will create a FylSync Vault subfolder here."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let location = try SyncService.location(url)
            var candidate = job
            candidate.settings.vaultLocation = location
            try SyncService.checkSeparation(model.jobs.filter { $0.id != job.id } + [candidate])
            draft.vaultLocation = location
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func save() {
        var settings = draft
        filters.apply(to: &settings)
        settings.vaultMode = mode
        if mode != .off {
            settings.keepRuns = Int(runs)
            settings.keepDays = Int(age)
            guard (runs.isEmpty || (1...1000).contains(Int(runs) ?? 0)),
                  (age.isEmpty || (1...36500).contains(Int(age) ?? 0)) else {
                section = .vault
                issue = "Use 1–1,000 runs and 1–36,500 days, or leave blank."
                return
            }
            settings.maxVaultBytes = nil
            if !size.isEmpty {
                guard let gb = Double(size.replacingOccurrences(of: ",", with: ".")),
                      (0.000000001...1_000_000).contains(gb) else {
                    section = .vault
                    issue = "Enter a positive size in GB, or leave blank."
                    return
                }
                settings.maxVaultBytes = Int64((gb * 1e9).rounded())
            }
        }
        if changedRetention && !accepted {
            section = .vault
            issue = "Confirm that older eligible runs can move to Trash."
            return
        }
        do { try model.saveSettings(settings, for: job) }
        catch { issue = error.localizedDescription }
    }
}

struct BuiltInExclusionsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Built-in exclusions").font(.title3.bold())
            Text("FylSync skips these names on both sides at any depth, even if they match an include pattern. Existing copies stay in place.")
            group("macOS and file metadata", BuiltInExclusions.finder.patterns + BuiltInExclusions.metadata.patterns)
            group("Windows system files and recycle bins", BuiltInExclusions.windows.patterns)
            group("Other sync tools", BuiltInExclusions.syncTools.patterns)
            Text("Matching ignores case. * matches any text. ␍ is a carriage return in the Finder icon filename.")
                .foregroundStyle(.secondary)
            Divider()
            Label("Compare checks autorun.inf separately and skips files with Windows launch commands.", systemImage: "shield")
            Label("Unfinished transfers (.fylsync-tmp-*) stop Compare so you can check them before syncing.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.ochre)
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .frame(width: 436, alignment: .leading).padding(18)
    }

    private func group(_ title: String, _ patterns: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 5) {
                ForEach(patterns.sorted(), id: \.self) { pattern in
                    Text(verbatim: pattern.replacingOccurrences(of: "\r", with: "␍"))
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
    }
}
