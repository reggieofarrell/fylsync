import SwiftUI

struct PairSettingsView: View {
    enum Section: String, CaseIterable {
        case rules = "Sync rules", exclusions = "Exclusions", vault = "Version vault"
    }
    @ObservedObject var model: FylSyncModel
    let job: Job
    @State private var section: Section
    @State private var draft: SyncSettings
    @State private var patterns: String
    @State private var analysisFiles: Bool
    @State private var backups: Bool
    @State private var limitText: String
    private var limit: Int { Int(limitText) ?? 0 }
    @State private var retain = false
    @State private var accepted = false
    @State private var issue: String?

    init(model: FylSyncModel, job: Job, section: Section = .rules) {
        self.model = model
        self.job = job
        let settings = job.settings
        _section = State(initialValue: section)
        _draft = State(initialValue: settings)
        _analysisFiles = State(initialValue: settings.exclusions.contains("*.asd"))
        _backups = State(initialValue: settings.exclusions.contains("Backup/"))
        _patterns = State(initialValue: settings.exclusions.filter { $0 != "*.asd" && $0 != "Backup/" }.joined(separator: "\n"))
        _limitText = State(initialValue: String(settings.keepRuns ?? 10))
        _retain = State(initialValue: settings.keepRuns != nil)
    }

    private var changedRetention: Bool { retain && job.settings.keepRuns != limit }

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
        .frame(width: 516, height: 458).padding(22)
        .onChange(of: section) { issue = nil }
        .onChange(of: limit) { accepted = false }
        .onChange(of: retain) { accepted = false }
    }

    private var rules: some View {
        Group {
            Text("Sync mode").font(.headline)
            Picker("Sync mode", selection: $draft.mode) {
                ForEach(SyncMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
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
        Group {
            Text("Skip on both sides").font(.headline)
            Toggle("Analysis files  ·  *.asd", isOn: $analysisFiles)
            Toggle("Backup folders  ·  Backup/", isOn: $backups)
            Divider()
            Text("Additional patterns").font(.headline)
            Text("One per line. * matches within a name, ? matches one character and ** spans folders. Paths and names starting with / match from the root.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $patterns)
                .font(.system(.body, design: .monospaced)).scrollContentBackground(.hidden)
                .padding(6).frame(height: 82).background(Color.canvas, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityLabel("Additional exclusion patterns")
            Text("Excluded items stay out of the comparison. FylSync will not copy or delete them.")
                .font(.callout).foregroundStyle(Color.ochre)
        }
    }

    private var vault: some View {
        Group {
            Label("Recovery copies on this Mac", systemImage: "archivebox")
                .font(.headline).foregroundStyle(Color.inkBlue)
            Text("By default, FylSync keeps every recovery folder. An independent backup is still important.")
                .foregroundStyle(.secondary)
            Toggle("Limit the number of verified runs kept for this pair", isOn: $retain)
            if retain {
                HStack {
                    Text("Keep the most recent")
                    TextField("Runs", text: $limitText)
                        .frame(width: 58).multilineTextAlignment(.trailing)
                    Stepper("Runs", value: Binding(get: { min(max(limit, 1), 1000) },
                                                  set: { limitText = String($0) }), in: 1...1000).labelsHidden()
                    Text("verified runs")
                }
                Label("After verification, FylSync can move older eligible recovery folders to Trash. Only unmodified runs created with retention support qualify.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ochre)
                if changedRetention {
                    Toggle("Allow older eligible runs to move to Trash.", isOn: $accepted)
                }
            }
        }
    }

    private func save() {
        var settings = draft
        settings.exclusions = []
        if analysisFiles { settings.exclusions.append("*.asd") }
        if backups { settings.exclusions.append("Backup/") }
        for line in patterns.split(whereSeparator: { $0.isNewline }) {
            let rule = line.trimmingCharacters(in: .whitespaces)
            if !rule.isEmpty && !settings.exclusions.contains(rule) { settings.exclusions.append(rule) }
        }
        settings.keepRuns = retain ? limit : nil
        if retain && !(1...1000).contains(limit) {
            section = .vault
            issue = "Choose between 1 and 1,000 runs."
            return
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
