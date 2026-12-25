// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers

struct PersonalSetupView: View {
    @ObservedObject var model: FylSyncModel
    @Binding var step: PersonalSetup
    let leave: () -> Void
    @State private var selection: URL?

    private var titles: [String] { ["Create", "Import", "Enable Drive", "Sign in"] }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 8) {
                ForEach(titles.indices, id: \.self) { index in
                    if index > 0 { Rectangle().fill(Color.hairline).frame(height: 1) }
                    HStack(spacing: 5) {
                        Image(systemName: index < step.index ? "checkmark.circle.fill" : "\(index + 1).circle.fill")
                            .font(.system(size: 17))
                        Text(titles[index]).font(.callout.weight(.medium))
                    }.fixedSize().foregroundStyle(index == step.index ? Color.inkBlue :
                                                    index < step.index ? Color.pine : Color.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.index + 1) of 4, \(titles[step.index])")
            VStack(alignment: .leading, spacing: 13) {
                switch step {
                case .create:
                    Text("Set up Google Personal mode").font(.title3.bold())
                    Text("Each collaborator sets up their own connection once. Only the Google account that creates it can use it.")
                    Divider()
                    instruction("person.crop.circle", "Open Google Cloud with the account you’ll use for Drive. Create a new project or select an existing Personal mode project.")
                    instruction("desktopcomputer", "Choose **Desktop app** as the application type. You can name it **FylSync**. Leave the AI agent option unchecked.")
                    instruction("arrow.down.doc", "Review Google’s policy. If you agree, accept it and click **Continue**. Choose **Download JSON** before closing the dialog.")
                    consoleButton("Open Personal mode", PersonalSetup.onboarding)
                case .choose:
                    Text("Import the Desktop app JSON").font(.title3.bold())
                    Text("Choose the file you downloaded from Google Cloud. You can also use an existing Desktop app client you trust.")
                    instruction("lock.shield", "Keep this file private and outside your synced folders. FylSync checks it locally before you sign in.")
                    instruction("questionmark.circle", "Missed the download? Go back and create a new Desktop app client in your Personal mode project.")
                    if selection != nil { ProgressView("Checking the file…").controlSize(.small) }
                case .enable(let file):
                    Text("Enable the Google Drive API").font(.title3.bold())
                    project(file)
                    Text("Open the API page with the same Google account. Check the selected project and click **Enable**. If you see **Manage** or **API enabled**, you’re ready.")
                    consoleButton("Open Google Drive API", file.driveAPI)
                    Text("Return here once Drive is enabled. FylSync checks access when you sign in.")
                        .font(.callout).foregroundStyle(.secondary)
                case .review(let file):
                    Text("Connect your Google account").font(.title3.bold())
                    project(file)
                    Text("For Personal mode, choose the account that created the client. Review the app and permissions in your browser.")
                    instruction("externaldrive.badge.checkmark", "Syncing existing folders requires permission to **see, edit, create and delete all your Google Drive files**.")
                    instruction("lock", "After verifying access, FylSync saves the connection in this Mac’s Keychain. You can disconnect at any time.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(17).fylsyncPanel()
            if let error = model.driveError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.danger).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { model.driveError = nil; leave() }.keyboardShortcut(.cancelAction)
                Spacer()
                if step.index > 0 {
                    Button("Back") { model.driveError = nil; step = step.previous }
                        .disabled(selection != nil)
                }
                Group {
                    switch step {
                    case .create: Button("I have the JSON") { model.driveError = nil; step = .choose }
                    case .choose: Button("Choose Desktop JSON…") { chooseFile() }
                    case .enable(let file): Button("I’ve enabled Drive") { model.driveError = nil; step = .review(file) }
                    case .review(let file): Button("Sign in with Google") { model.drive(.reviewed(file.client)) }
                    }
                }
                .buttonStyle(FylSyncButtonStyle(prominent: true))
                .disabled(selection != nil || (model.demo && (step.index == 1 || step.index == 3)))
            }
        }
        .task(id: selection) {
            guard let url = selection else { return }
            let result = await Task.detached { Result { try DesktopClientFile.read(url) } }.value
            guard !Task.isCancelled, selection == url else { return }
            selection = nil
            switch result {
            case .success(let file): step = .enable(file)
            case .failure(let error): model.driveError = error.localizedDescription
            }
        }
    }

    private func instruction(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Color.inkBlue).frame(width: 18)
            Text(text)
        }
    }

    private func project(_ file: DesktopClientFile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Desktop client loaded", systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.medium)).foregroundStyle(Color.pine)
            if let id = file.projectID {
                Text("Project ID  ·  \(id)").font(.callout.monospaced()).textSelection(.enabled)
            } else {
                Text("No project ID in this file. Select the project that created this client in Google Cloud.")
                    .foregroundStyle(Color.ochre).font(.callout)
            }
        }
    }

    private func consoleButton(_ title: String, _ url: URL) -> some View {
        Button {
            model.driveError = NSWorkspace.shared.open(url) ? nil : "Couldn’t open your browser. Check your default browser and try again."
        } label: {
            HStack { Text(title); Image(systemName: "arrow.up.right") }
        }.buttonStyle(FylSyncButtonStyle()).disabled(model.demo)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        panel.message = "Choose the Desktop app JSON you downloaded from Google Cloud."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.driveError = nil
        selection = url
    }
}
