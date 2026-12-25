// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct FileUsePanel: View {
    let report: FileUseReport
    var restoring = false

    var body: some View {
        let groups = Dictionary(grouping: report.matches, by: \.app)
        VStack(alignment: .leading, spacing: 7) {
            if report.fileCount > 0 {
                Label(report.fileCount == 1 ? "1 file is in use" : "\(report.fileCount) files are in use",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ochre).font(.headline)
                Text(restoring
                     ? "Save and close the file, then check again. FylSync keeps the existing file and restores a separate copy."
                     : "Save and close these files, then check again. Continuing could interrupt work or copy an unfinished version.")
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(groups.keys.sorted(), id: \.self) { name in
                            Text(name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                            ForEach(groups[name, default: []].sorted { ($0.file, $0.pid) < ($1.file, $1.pid) }, id: \.self) { hit in
                                HStack(spacing: 8) {
                                    Image(systemName: hit.writable ? "pencil" : "eye").frame(width: 14)
                                    Text(finderPath(hit.file)).lineLimit(1).truncationMode(.middle)
                                        .help(finderPath(hit.file)).textSelection(.enabled)
                                    Spacer(minLength: 0)
                                    Text(hit.writable ? "Open for writing" : "Open for reading")
                                        .foregroundStyle(.secondary).fixedSize()
                                }
                            }
                        }
                    }.padding(.trailing, 10)
                }
                .frame(height: min(102, CGFloat(groups.count + report.matches.count) * 22))
                .scrollIndicators(.visible)
            }
            if report.unavailable {
                Label("FylSync couldn’t check open files. Close affected files before continuing.",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.ochre)
            }
        }
        .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(Color.ochre.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct FileUseControls: View {
    @ObservedObject var model: FylSyncModel
    var body: some View {
        if model.checkingUse {
            ProgressView().controlSize(.small)
            Text("Checking open files…").font(.callout).foregroundStyle(.secondary)
        } else if model.fileUse.needsReview {
            Button("Check Again") { model.checkFileUse() }
        }
    }
}
