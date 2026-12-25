// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct ConflictReview: View {
    @ObservedObject var model: FylSyncModel
    let batch: ConflictBatch
    @State private var includeHidden = false
    @State var choices = [ConflictGroup:Resolution]()

    var body: some View {
        let items = includeHidden ? batch.allChecked : batch.items
        let groups = Dictionary(grouping: items, by: \.conflictGroup)
        let edits = batch.edits(choices, includeHidden: includeHidden)
        let proposed: (Change) -> Resolution = { [batch] item in
            edits[item.path] ?? item.resolution(in: batch.job, overrides: batch.original)
        }
        let deletes = items.lazy.filter { item in
            let action = item.effective(proposed(item))
            return action == .deleteLocal || action == .deleteRemote
        }.count
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Resolve conflicts").font(.title2.bold())
                Spacer()
                Text(batch.job.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if batch.items.count < batch.allChecked.count {
                Picker("Apply to", selection: $includeHidden) {
                    Text("Current results (\(batch.items.count))").tag(false)
                    Text("All checked (\(batch.allChecked.count))").tag(true)
                }.pickerStyle(.segmented).onChange(of: includeHidden) { choices.removeAll() }
            }
            if items.isEmpty {
                Text("No checked conflicts in these results. Choose All checked to include conflicts hidden by your filters.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(includeHidden ? "Includes checked conflicts hidden by your filters." : "Only checked conflicts in the current results will change.")
                    .foregroundStyle(includeHidden ? Color.ochre : .secondary)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(ConflictGroup.allCases, id: \.self) { group in
                        if let items = groups[group], let example = items.first {
                            HStack {
                                Text(group.title(batch.job)).fontWeight(.medium)
                                Text("\(items.count)").foregroundStyle(.secondary).monospacedDigit()
                                Spacer()
                                Picker(group.title(batch.job), selection: Binding(
                                    get: { choices[group] }, set: { choices[group] = $0 })) {
                                    Text("Leave as is").tag(Resolution?.none)
                                    ForEach(group.choices, id: \.self) { choice in
                                        Text(example.choice(choice, job: batch.job)).tag(Optional(choice))
                                    }
                                }.labelsHidden().frame(width: 187)
                            }
                        }
                    }
                }.padding(14).fylsyncPanel()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            let next = proposed(item)
                            let action = item.effective(next)
                            HStack(spacing: 10) {
                                Text(finderPath(item.path)).lineLimit(1).truncationMode(.middle).help(finderPath(item.path))
                                Spacer(minLength: 0)
                                Text(item.choice(next, job: batch.job)).fontWeight(.medium).fixedSize()
                                    .foregroundStyle(action == .deleteLocal || action == .deleteRemote
                                                     ? Color.danger : edits[item.path] == nil ? .secondary : .inkBlue)
                                    .help(item.explanation(next, job: batch.job))
                            }.font(.callout).padding(.horizontal, 12).frame(height: 30)
                            Divider()
                        }
                    }
                }.frame(height: min(123, CGFloat(items.count) * 31)).fylsyncPanel()
            }
            if deletes > 0 {
                Label(deletes == 1 ? "1 file marked for deletion." : "\(deletes) files marked for deletion.",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.danger)
            }
            Text("This updates the preview only. Review the changes before syncing.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(edits.isEmpty ? "Update Preview" : "Update Preview (\(edits.count))") {
                    model.resolveConflicts(batch.id, choices: choices, includeHidden: includeHidden)
                }.disabled(edits.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 520)
    }
}
