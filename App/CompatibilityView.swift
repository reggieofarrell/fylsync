// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct SkippedItemsWarning: View {
    let issues: [ScanIssue]

    var body: some View {
        let count = issues.count
        let autorun = issues.contains(where: \.autorunWarning)
        let summary = "\(count) \(count == 1 ? "issue" : "issues") · Affected paths are skipped on both sides."
        Label(autorun ? "autorun.inf warning · " + summary : summary,
              systemImage: autorun ? "exclamationmark.shield.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(Color.ochre).font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}

struct CompatibilityView: View {
    let job: Job
    let report: CompatibilityReport
    let done: () -> Void
    @State private var query = ""

    private func side(_ issue: ScanIssue) -> String {
        switch issue.side {
        case .left: return job.leftTitle
        case .right: return job.rightTitle
        case .both: return "Both sides"
        }
    }

    var body: some View {
        let clean = report.issues.isEmpty
        let autorun = report.issues.contains(where: \.autorunWarning)
        let results = report.issues.filter {
            query.isEmpty || $0.path.localizedStandardContains(query) ||
                finderPath($0.path).localizedStandardContains(query) ||
                $0.reason.localizedStandardContains(query) || side($0).localizedStandardContains(query)
        }
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label(report.metadataOnly ? "Compatibility scan" : "Skipped items", systemImage: "checklist")
                    .font(.title2.bold())
                Spacer()
                Text(job.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            VStack(alignment: .leading, spacing: 8) {
                Label(clean ? "No compatibility issues found" :
                      "\(report.issues.count) \(report.issues.count == 1 ? "issue" : "issues") found",
                      systemImage: clean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.headline).foregroundStyle(clean ? Color.pine : Color.ochre)
                Text("Eligible files   ·   \(job.leftTitle)  \(report.leftCount)   ·   \(job.rightTitle)  \(report.rightCount)")
                    .monospacedDigit()
                if autorun {
                    Label("Review autorun.inf before using this drive on Windows. A warning doesn’t confirm malware.", systemImage: "exclamationmark.shield.fill")
                        .foregroundStyle(Color.ochre).fixedSize(horizontal: false, vertical: true)
                }
                Text(report.metadataOnly ?
                     "Read-only check using current filters. Compare checks file contents and may find additional issues." :
                     "The comparison skipped these paths and their contents on both sides. Their sync history stays in place.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).fylsyncPanel()
            if !clean {
                HStack {
                    TextField("Search paths, reasons or sides", text: $query).textFieldStyle(.roundedBorder)
                    Text("\(results.count) of \(report.issues.count)").foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results, id: \.self) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(side(item)).font(.caption.weight(.semibold)).foregroundStyle(Color.inkBlue)
                                Text(verbatim: item.displayPath).font(.body.weight(.medium)).help(item.path.debugDescription)
                                Text(verbatim: item.reason).font(.callout).foregroundStyle(item.autorunWarning ? Color.ochre : Color.secondary)
                            }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(12)
                            Divider()
                        }
                        if results.isEmpty { Text("No matching issues.").foregroundStyle(.secondary).padding() }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 285).fylsyncPanel()
                Text(autorun ? "Scan the affected drive with up-to-date antivirus software. FylSync leaves existing files in place." :
                     "Fix the issue or exclude the item in Sync Settings → Filters, then compare again.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Text("No files changed by this check.").foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: done).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 620)
    }
}
