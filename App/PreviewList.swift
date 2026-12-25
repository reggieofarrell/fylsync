import SwiftUI

struct PreviewList: View {
    @ObservedObject var model: FylSyncModel
    let plan: Plan
    @State private var query = ""
    @State private var filter: ReviewFilter = .all

    var body: some View {
        let counts = ReviewCounts(plan, model.resolutions)
        let all = ReviewCounts(plan, model.resolutions, includeUnchecked: true)
        let items = plan.changes.filter {
            filter.includes($0, resolution: $0.resolution(in: plan.job, overrides: model.resolutions))
                && (query.isEmpty || $0.path.localizedCaseInsensitiveContains(query) || finderPath($0.path).localizedCaseInsensitiveContains(query) || finderPath($0.moveFrom ?? "").localizedCaseInsensitiveContains(query) || $0.moveFrom?.localizedCaseInsensitiveContains(query) == true)
        }
        let visible = Set(items.map(\.path))
        let shown = visible.subtracting(plan.skipped).count
        VStack(alignment: .leading, spacing: 10) {
            if let message = counts.warning(plan) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ochre).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 9) {
                Text("Changes").font(.system(size: 17, weight: .semibold)).fixedSize().layoutPriority(2)
                Text("\(plan.changes.count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(.quaternary, in: Capsule()).fixedSize().layoutPriority(2)
                if all.conflicts > 0 {
                    Button("Resolve conflicts (\(counts.conflicts))…") { model.reviewConflicts(visible: visible) }
                        .controlSize(.small).fixedSize()
                        .disabled(counts.conflicts == 0 || !model.idle)
                        .help("Set choices for checked conflicts in the current results or across the comparison.")
                    if model.canUndoBatch {
                        Button { model.undoBatch() } label: {
                            Label("Undo bulk resolution", systemImage: "arrow.uturn.backward").labelStyle(.iconOnly)
                        }.controlSize(.small).help("Undo the last bulk conflict resolution")
                    }
                }
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    filters(all).pickerStyle(.segmented).controlSize(.small).fixedSize()
                    filters(all).pickerStyle(.menu).frame(width: 165)
                }.layoutPriority(1)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search files", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Clear search")
                    }
                }.padding(.horizontal, 9).frame(minWidth: 116, idealWidth: 170, maxWidth: 185, minHeight: 26)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.hairline))
            }
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    Toggle("Include visible changes", isOn: Binding(
                        get: { shown == items.count && !items.isEmpty },
                        set: { model.selectChanges(.include(visible, $0)) }))
                        .labelsHidden().toggleStyle(.checkbox).disabled(items.isEmpty)
                        .overlay {
                            if shown > 0 && shown < items.count {
                                Image(systemName: "minus.square.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.accentColor)
                                    .font(.system(size: 16)).allowsHitTesting(false)
                            }
                        }
                        .help("Check or uncheck visible results")
                    Text("File").frame(maxWidth: .infinity, alignment: .leading)
                    Text(plan.job.leftTitle).frame(width: 96, alignment: .trailing)
                    Text("Action").frame(width: 161)
                    Text(plan.job.rightTitle).frame(width: 96, alignment: .leading)
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .frame(height: 34).padding(.horizontal, 18).background(Color.primary.opacity(0.023))
                Divider()
                if items.isEmpty {
                    ContentUnavailableView("No matching files", systemImage: "magnifyingglass",
                                           description: Text("Clear your search or switch to All."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                ChangeLine(job: plan.job, item: item, included: Binding(
                                    get: { !plan.skipped.contains(item.path) },
                                    set: { model.selectChanges(.include([item.path], $0)) }), resolution: Binding(
                                    get: { item.resolution(in: plan.job, overrides: model.resolutions) },
                                    set: { model.resolutions[item.path] = $0 }))
                            }
                        }
                    }.id(filter)
                }
                Divider()
                HStack(spacing: 11) {
                    Text("\(counts.selected) of \(plan.changes.count) selected")
                        .fontWeight(.semibold).monospacedDigit()
                    if items.count < plan.changes.count {
                        Text("\(items.count) visible · \(counts.selected - shown) selected outside results")
                            .foregroundStyle(Color.ochre).lineLimit(1)
                    } else {
                        if counts.toRight > 0 {
                            Label("\(counts.toRight)", systemImage: "arrow.right").foregroundStyle(Color.inkBlue).help("Copies to right")
                        }
                        if counts.toLeft > 0 {
                            Label("\(counts.toLeft)", systemImage: "arrow.left").foregroundStyle(Color.iris).help("Copies to left")
                        }
                        if counts.moves > 0 { Label("\(counts.moves)", systemImage: "arrow.turn.up.right").foregroundStyle(Color.pine).help("Moves") }
                        if counts.deletes > 0 { Label("\(counts.deletes)", systemImage: "trash").foregroundStyle(Color.danger).help("Deletions") }
                    }
                    Spacer(minLength: 4)
                    Button("All") { model.selectChanges(.all) }.help("Select all changes, including hidden results")
                    Button("None") { model.selectChanges(.none) }.help("Uncheck all changes")
                    Button("Only results") { model.selectChanges(.only(visible)) }
                        .disabled(items.isEmpty).help("Select only the visible changes")
                }
                .buttonStyle(.link).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 17).frame(height: 39)
            }.fylsyncPanel()
        }.padding(.top, 2)
    }

    private func filters(_ counts: ReviewCounts) -> some View {
        Picker("Show changes", selection: $filter) {
            ForEach(ReviewFilter.allCases, id: \.self) { item in
                Text(label(for: item, counts: counts)).tag(item)
            }
        }.labelsHidden()
    }

    private func label(for item: ReviewFilter, counts: ReviewCounts) -> String {
        switch item {
        case .all: return "All"
        case .leftOnly: return (plan.job.isDrive ? "Mac only" : "Left only") + " \(counts.leftOnly)"
        case .rightOnly: return (plan.job.isDrive ? "Drive only" : "Right only") + " \(counts.rightOnly)"
        case .move: return "Moves \(counts.moves)"
        case .conflict: return "Conflicts \(counts.conflicts)"
        case .overwrite: return "Replacements \(counts.replaces)"
        case .delete: return "Deletions \(counts.deletes)"
        }
    }
}

private struct ChangeLine: View {
    let job: Job
    let item: Change
    @Binding var included: Bool
    @Binding var resolution: Resolution
    @State private var hovering = false
    private var actual: Action { item.effective(resolution) }
    private var deleting: Bool { actual == .deleteRemote || actual == .deleteLocal }
    private var appearance: (String, String, Color) {
        if item.moveFrom != nil {
            let target = actual == .upload ? (job.isDrive ? "on Drive" : "right") : (job.isDrive ? "on Mac" : "left")
            return ("Move " + target, "arrow.turn.up.right", .pine)
        }
        if job.isDrive {
            switch actual {
            case .deleteRemote: return ("Delete on Drive", "trash", .danger)
            case .deleteLocal: return ("Delete on Mac", "trash", .danger)
            case .upload: return (item.remote == nil ? "Upload" : "Replace on Drive", "arrow.right", .inkBlue)
            case .download: return (item.local == nil ? "Download" : "Replace on Mac", "arrow.left", .iris)
            case .conflict: return ("Conflict", "exclamationmark.triangle", .ochre)
            }
        }
        switch actual {
        case .deleteRemote: return ("Delete right", "trash", .danger)
        case .deleteLocal: return ("Delete left", "trash", .danger)
        case .upload: return (item.remote == nil ? "Copy right" : "Replace right", "arrow.right", .inkBlue)
        case .download: return (item.local == nil ? "Copy left" : "Replace left", "arrow.left", .iris)
        case .conflict: return ("Conflict", "exclamationmark.triangle", .ochre)
        }
    }
    var body: some View {
        let path = item.path as NSString
        HStack(spacing: 9) {
            Toggle("Include \(finderPath(item.path))", isOn: $included).toggleStyle(.checkbox).labelsHidden()
                .accessibilityIdentifier("fylsync.include." + item.path)
                .help("Include \(finderPath(item.path)) in this sync")
            HStack(spacing: 11) {
                FileGlyph(name: item.path)
                VStack(alignment: .leading, spacing: 3) {
                    Text(finderPath(path.lastPathComponent)).font(.system(size: 13, weight: .medium))
                    if let previous = item.moveFrom {
                        Text("From  " + finderPath(previous)).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text("To  " + finderPath(item.path)).font(.system(size: 11)).foregroundStyle(Color.pine)
                    } else {
                        Text(path.deletingLastPathComponent.isEmpty ? "Top level" : finderPath(path.deletingLastPathComponent))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }.lineLimit(1).truncationMode(.middle)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .opacity(included ? 1 : 0.56)
                .help(item.moveFrom.map { "From  " + finderPath($0) + "\nTo  " + finderPath(item.path) } ?? finderPath(item.path))
            stamp(item.local, alignment: .trailing)
            Group {
                if !included {
                    Label("Skipped", systemImage: "minus.circle").foregroundStyle(.secondary)
                } else if item.action == .conflict {
                    Menu {
                        Text("Conflicting changes")
                        ForEach(item.conflictGroup.choices, id: \.self) { choice in
                            Button { resolution = choice } label: {
                                if resolution == choice {
                                    Label(item.choice(choice, job: job), systemImage: "checkmark")
                                } else { Text(item.choice(choice, job: job)) }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(item.choice(resolution, job: job))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        }.padding(.horizontal, 9).frame(height: 25)
                        .background((deleting ? Color.danger : .ochre).opacity(0.105), in: Capsule())
                        .foregroundStyle(deleting ? Color.danger : .ochre)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .fixedSize()
                } else {
                    let style = appearance
                    HStack(spacing: 5) {
                        if actual != .upload || item.moveFrom != nil { Image(systemName: style.1) }
                        Text(style.0)
                        if actual == .upload && item.moveFrom == nil { Image(systemName: style.1) }
                    }.padding(.horizontal, 10).frame(height: 24)
                    .foregroundStyle(style.2)
                    .background(style.2.opacity(0.085), in: Capsule())
                }
            }
            .lineLimit(1).font(.system(size: 12, weight: .semibold))
            .frame(width: 161).help(included ? item.explanation(resolution, job: job) : "Unchecked for this run only")
            stamp(item.remote, alignment: .leading)
        }.padding(.horizontal, 18).frame(height: item.moveFrom == nil ? 56 : 69)
        .background(hovering ? Color.inkBlue.opacity(0.045) : .clear)
        .overlay(alignment: .bottom) { Divider().padding(.leading, 18) }
        .onHover { hovering = $0 }
    }

    private func stamp(_ version: Stamp?, alignment: Alignment) -> some View {
        Text(version.map { fileSize($0.size) } ?? "—").foregroundStyle(version == nil ? .tertiary : .secondary)
            .font(.system(size: 12)).monospacedDigit().lineLimit(1)
            .frame(width: 96, alignment: alignment)
            .help(version.map { "\($0.size) bytes\nSHA-256: \($0.digest)" } ?? "File absent")
    }
}
