// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct VaultView: View {
    @ObservedObject var model: FylSyncModel
    let job: Job
    @State private var search = ""
    @State private var deletedOnly = false
    @State private var clearRuns: Set<String>? = nil
    @State private var selected: VaultVersion.ID?

    init(model: FylSyncModel, job: Job, selection: VaultVersion.ID? = nil) {
        self.model = model
        self.job = job
        _selected = State(initialValue: selection)
    }

    private var results: [VaultVersion] {
        model.vault.items.filter {
            (!deletedOnly || $0.deleted) && (search.isEmpty || $0.path.localizedStandardContains(search) || finderPath($0.path).localizedStandardContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "archivebox.fill").font(.title2).foregroundStyle(Color.inkBlue)
                Text("Version Vault").font(.title2.bold())
                Spacer()
                Text(job.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let work = model.work {
                WorkProgress(model: model, status: work)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).fylsyncPanel()
            } else if let preview = model.restorePlan {
                confirmation(preview)
            } else {
                browser(results)
            }
        }
        .padding(22).frame(width: 736, height: 536)
        .background(Color.canvas)
        .interactiveDismissDisabled(model.busy)
        .alert("Clear Version Vault for this pair?", isPresented: Binding(
            get: { clearRuns != nil }, set: { if !$0 { clearRuns = nil } }
        ), presenting: clearRuns) { runs in
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                selected = nil
                model.clearVault(job, runs: runs)
            }
        } message: { _ in
            Text("Move all \(model.vault.items.count) verified copies (\(fileSize(model.vault.bytes))) for “\(job.name)” at this location to Trash, including hidden results? Working files and interrupted runs stay in place. Empty Trash separately to free space.")
        }
    }

    @ViewBuilder private func browser(_ items: [VaultVersion]) -> some View {
        let chosen = items.first { $0.id == selected }
        HStack {
            Text(job.settings.historyMode.title).font(.callout.weight(.medium))
            Spacer()
            Text("\(model.vault.incomplete ? "At least " : "")\(fileSize(model.demo ? model.vault.bytes : model.vault.allocated)) on disk · \(fileSize(model.vault.bytes)) verified")
                .monospacedDigit().foregroundStyle(.secondary)
                .help("Estimated allocation includes interrupted runs. APFS clones may share space. Limits count verified file sizes.")
        }.font(.callout)
        HStack(spacing: 14) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search filenames or folders", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
            }.padding(9).fylsyncPanel(radius: 8)
            Toggle("Deleted only", isOn: $deletedOnly).toggleStyle(.checkbox)
        }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("File").frame(maxWidth: .infinity, alignment: .leading)
                Text("Saved from").frame(width: 110, alignment: .leading)
                Text("Saved on").frame(width: 146, alignment: .leading)
                Text("Size").frame(width: 76, alignment: .trailing)
            }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 9).background(Color.primary.opacity(0.025))
            Divider()
            if items.isEmpty {
                let empty = model.vault.items.isEmpty
                ContentUnavailableView(empty ? "No verified versions yet" : "No matching files",
                    systemImage: empty ? "archivebox" : "magnifyingglass",
                    description: Text(empty ? job.settings.historyMode == .off ? "Version Vault is off for this pair. Interrupted runs may still be available in Finder." : "Saved copies from completed syncs appear here. Use Show in Finder to inspect other runs." : "Try another name or change the filter."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            row(item, chosen?.id == item.id)
                            Divider().padding(.leading, 14)
                        }
                    }
                }
            }
        }.frame(maxHeight: .infinity).fylsyncPanel()
        if let issue = model.vaultError {
            HStack {
                Text(issue).foregroundStyle(Color.danger).lineLimit(3).help(issue).textSelection(.enabled)
                Spacer()
                Button("Refresh") { model.openVault() }
            }
        } else if model.vault.unavailable > 0 {
            Label("Some saved folders changed or are unavailable. Check them in Finder.", systemImage:"exclamationmark.triangle")
                .font(.callout).foregroundStyle(Color.ochre)
        } else {
            Text(model.demo ? "Sample versions • Restore is disabled in the demo." :
                 "Restores one file to \(job.leftTitle). Existing files are kept. Sync separately to share the change.")
                .font(.callout).foregroundStyle(.secondary)
        }
        HStack(spacing: 10) {
            Button { model.showVault() } label: { Label("Show in Finder", systemImage: "folder") }
                .buttonStyle(FylSyncButtonStyle()).disabled(model.demo || (model.vault.items.isEmpty && model.vault.unavailable == 0 && model.vault.allocated == 0))
            Text("\(items.count) " + (items.count == 1 ? "version" : "versions")).foregroundStyle(.secondary)
            Spacer()
            Button("Clear Vault…", role: .destructive) { clearRuns = model.vault.runs }
                .disabled(model.demo || model.vault.items.isEmpty || model.vaultError != nil)
            Button("Done") { model.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(FylSyncButtonStyle())
            Button { if let chosen { model.reviewRestore(chosen) } } label: {
                Label("Restore…", systemImage: "arrow.uturn.backward")
            }.buttonStyle(FylSyncButtonStyle(prominent: true)).disabled(chosen == nil)
        }
    }

    private func row(_ item: VaultVersion, _ active: Bool) -> some View {
        let path = item.path as NSString
        return Button { selected = item.id } label: {
            HStack(spacing: 10) {
                FileGlyph(name: item.path)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(finderPath(path.lastPathComponent)).font(.body.weight(.medium)).truncationMode(.middle)
                        if item.deleted {
                            Text("Deleted").font(.caption.weight(.medium)).foregroundStyle(Color.ochre)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.ochre.opacity(0.09), in: Capsule()).fixedSize()
                        }
                    }
                    Text(path.deletingLastPathComponent.isEmpty ? "Top level" : finderPath(path.deletingLastPathComponent))
                        .font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(item.remote ? job.rightTitle : job.leftTitle).frame(width: 110, alignment: .leading)
                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.callout).frame(width: 146, alignment: .leading)
                Text(fileSize(item.stamp.size)).monospacedDigit().frame(width: 76, alignment:.trailing)
            }.lineLimit(1).padding(.horizontal, 14).frame(height: 58)
                .background(active ? Color.inkBlue.opacity(0.12) : Color.clear)
                .overlay(alignment: .leading) { if active { Rectangle().fill(Color.inkBlue).frame(width: 3) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            .help(finderPath(item.path) + " • " + item.date.formatted(date:.complete, time:.standard))
    }

    @ViewBuilder private func confirmation(_ preview: RestorePlan) -> some View {
        let item = preview.item
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Restore this version?").font(.title3.bold())
                HStack(spacing: 10) {
                    FileGlyph(name: item.path)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(finderPath(item.path)).font(.headline).textSelection(.enabled)
                        Text("\(item.remote ? job.rightTitle : job.leftTitle)  ·  \(item.date.formatted(date:.abbreviated, time:.standard))  ·  \(fileSize(item.stamp.size))")
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                Text("Restore to \(job.leftTitle)").font(.headline)
                Text(finderPath(preview.url.path)).textSelection(.enabled).lineSpacing(3)
                if preview.keepsExisting {
                    Label("That name is already taken. FylSync will save a separate copy with the name shown above.", systemImage: "doc.on.doc")
                        .foregroundStyle(Color.ochre)
                }
                if Exclusions(job.settings).excludes(preview.destination, false) {
                    Label("Your current filters exclude this path from sync.", systemImage:"line.3.horizontal.decrease.circle")
                        .foregroundStyle(Color.ochre)
                }
                Label("The vault copy stays in place. Review changes with Compare before syncing to \(job.rightTitle).", systemImage: "checkmark.shield")
                    .foregroundStyle(Color.pine)
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(22)
        }.frame(maxHeight: .infinity).fylsyncPanel()
        .onAppear { if !model.fileUse.needsReview { model.checkFileUse() } }
        if model.fileUse.needsReview {
            FileUsePanel(report: model.fileUse, restoring: preview.keepsExisting)
        }
        HStack {
            Button("Back") { model.backToVault() }.keyboardShortcut(.cancelAction).buttonStyle(FylSyncButtonStyle())
            Spacer()
            FileUseControls(model: model)
            Button(model.fileUse.needsReview ? "Restore Anyway" : preview.keepsExisting ? "Restore a Copy" : "Restore") {
                model.restore(preview, allowing: model.fileUse)
            }.buttonStyle(FylSyncButtonStyle(prominent:true)).disabled(model.demo || model.checkingUse)
        }
    }
}
