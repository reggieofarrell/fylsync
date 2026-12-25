// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

private func copyID(_ value: String) {
    guard let id = try? GoogleDrive.folderID(from: value) else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(id, forType: .string)
}

struct FolderLink: View {
    let pair: Job
    let left: Bool
    let path: String
    let demo: Bool
    private var drive: Bool { !left && pair.isDrive }
    var body: some View {
        Button {
            guard !demo else { return }
            if drive {
                if let url = driveFolderURL(pair.remote) { NSWorkspace.shared.open(url) }
            } else {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
            }
        } label: {
            HStack(spacing:4) {
                Text(drive ? path : finderPath((path as NSString).abbreviatingWithTildeInPath))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName:"arrow.up.right").font(.caption2).accessibilityHidden(true)
            }.foregroundStyle(Color.inkBlue).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(demo)
            .help((drive ? "Open in Google Drive\n" : "Open in Finder\n") + (drive ? path : finderPath(path)))
            .contextMenu {
                if drive && !demo {
                    Button("Copy Folder ID") { copyID(pair.remote) }
                }
            }
    }
}

struct DrivePicker: View {
    @StateObject var browser = FolderBrowser()
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var naming = false
    @State private var newName = ""
    let picked: (DriveChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName:"cloud.fill").foregroundStyle(Color.inkBlue).font(.title2)
                Text("Choose a Drive folder").font(.title2.bold())
                Spacer()
                if browser.busy { ProgressView().controlSize(.small) }
                HStack(spacing: 7) {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Drive folders", text:$search)
                        .textFieldStyle(.plain).focused($searching).onSubmit {
                            searching = false
                            browser.search(search)
                        }
                    if !search.isEmpty || !browser.location.search.isEmpty {
                        Button {
                            search = ""
                            browser.search("")
                        } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                    }
                }.padding(9).frame(width:257).fylsyncPanel(radius:8).disabled(browser.creating)
            }
            HStack(spacing:0) {
                sidebar
                Divider()
                VStack(alignment:.leading,spacing:0) {
                    navigation
                    Divider()
                    contents
                }.frame(maxWidth:.infinity, maxHeight:.infinity)
            }.fylsyncPanel()
            if let error = browser.error {
                Label(error, systemImage:"exclamationmark.triangle").font(.callout).foregroundStyle(Color.danger)
                    .lineLimit(3).help(error)
            } else if let choice = browser.choice {
                Label(choice.name, systemImage:"folder.fill").foregroundStyle(Color.inkBlue)
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Text("Select a folder or double-click to browse inside.").foregroundStyle(.secondary)
            }
            HStack(spacing:10) {
                Button {
                    newName = ""
                    naming = true
                } label: { Label("New Folder", systemImage:"folder.badge.plus") }
                    .buttonStyle(FylSyncButtonStyle()).disabled(browser.busy || !browser.writable)
                Spacer()
                Button("Cancel") { browser.stop(); dismiss() }
                    .keyboardShortcut(.cancelAction).buttonStyle(FylSyncButtonStyle()).disabled(browser.creating)
                Button("Select Folder") {
                    guard let target = browser.choice else { return }
                    browser.check(target.link) { valid in
                        picked(valid)
                        dismiss()
                    }
                }.buttonStyle(FylSyncButtonStyle(prominent:true))
                    .disabled(browser.busy || browser.choice == nil)
            }
        }.padding(22).frame(width:750,height:520).background(Color.canvas)
            .interactiveDismissDisabled(browser.creating)
            .onAppear { if browser.rows.isEmpty { browser.load(FolderLocation()) } }
            .onDisappear { browser.stop() }
            .sheet(isPresented:$naming) {
                VStack(alignment:.leading,spacing:15) {
                    Text("New folder in Google Drive").font(.title2.bold())
                    TextField("Folder name",text:$newName).controlSize(.large)
                    Text("Create inside “\(browser.location.title)”. This saves the folder to Drive even if you cancel the pair setup.")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    HStack {
                        Spacer()
                        Button("Cancel") { naming = false }.keyboardShortcut(.cancelAction)
                        Button("Create") { naming = false; browser.create(newName) }
                            .keyboardShortcut(.defaultAction).disabled((try? newDriveFolderName(newName)) == nil)
                    }
                }.padding(22).frame(width:390)
            }
    }

    private var sidebar: some View {
        VStack(alignment:.leading,spacing:5) {
            Text("Locations").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .padding(.leading,9).padding(.bottom,5)
            ForEach(FolderSection.allCases, id:\.self) { section in
                let active = section == browser.location.section && browser.location.search.isEmpty
                Button {
                    search = ""
                    searching = false
                    browser.load(FolderLocation(section:section))
                } label: {
                    HStack(spacing:8) {
                        Image(systemName:section.symbol).frame(width:19)
                        Text(section.rawValue)
                        Spacer(minLength:0)
                    }.padding(9).foregroundStyle(active ? Color.inkBlue : Color.primary)
                        .background(active ? Color.inkBlue.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius:7))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Spacer()
        }.padding(.vertical,16).padding(.horizontal,10).frame(width:174)
            .background(Color.primary.opacity(0.018)).disabled(browser.creating)
    }

    private var navigation: some View {
        let location = browser.location
        return HStack(spacing:9) {
            Button {
                browser.back(to:location.trail.count-1)
            } label: { Image(systemName:"chevron.left").frame(width:18,height:22) }
                .buttonStyle(.plain).disabled(location.trail.isEmpty).help("Back")
            Menu {
                Button(location.search.isEmpty ? location.section.rawValue : "Search results") { browser.back(to:0) }
                ForEach(location.trail.indices, id:\.self) { i in
                    Button(location.trail[i].name) { browser.back(to:i+1) }
                }
            } label: {
                Text(location.title).lineLimit(1).truncationMode(.middle).fontWeight(.semibold)
            }.menuStyle(.borderlessButton).fixedSize(horizontal:false,vertical:true)
            Spacer()
            Button { browser.load(location) } label: { Image(systemName:"arrow.clockwise") }
                .buttonStyle(.plain).help("Refresh folders").disabled(browser.busy)
        }.padding(.horizontal,14).frame(height:44).disabled(browser.creating)
    }

    @ViewBuilder private var contents: some View {
        if browser.rows.isEmpty && browser.more == nil {
            if browser.busy {
                ProgressView("Loading folders…").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if browser.error != nil {
                ContentUnavailableView("Couldn’t load folders", systemImage:"icloud.slash", description:Text("Use Refresh to try again."))
            } else {
                ContentUnavailableView("No folders here",systemImage:"folder",description:Text("Choose another location or search Drive."))
            }
        } else {
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(browser.rows) { row in
                        entry(row)
                        Divider().padding(.leading,48)
                    }
                    if browser.more != nil {
                        Button("Load more folders") { browser.load(browser.location, append:true) }
                            .padding(.vertical,10)
                    }
                }
            }.disabled(browser.busy)
        }
    }

    private func entry(_ row: DriveChoice) -> some View {
        let active = browser.selected == row.id
        return HStack(spacing:8) {
            Button { if !browser.busy { browser.selected = row.id } } label: {
                HStack(spacing:10) {
                    Image(systemName:"folder.fill").font(.title2).foregroundStyle(Color.inkBlue)
                    Text(row.name).fontWeight(.medium).truncationMode(.middle).layoutPriority(1)
                    Spacer(minLength:6)
                    if let owner = row.owner { Text(owner).font(.callout).foregroundStyle(.secondary).frame(maxWidth:125,alignment:.trailing) }
                    if active { Image(systemName:"checkmark").foregroundStyle(Color.inkBlue) }
                }.lineLimit(1).frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                .simultaneousGesture(TapGesture(count:2).onEnded { browser.enter(row) })
            Button { browser.enter(row) } label: {
                Image(systemName:"chevron.right").font(.callout.weight(.medium))
                    .foregroundStyle(.secondary).frame(width:26,height:32).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Browse inside \(row.name)").accessibilityLabel("Open \(row.name)")
        }.padding(.leading,16).padding(.trailing,9).frame(height:46)
            .background(active ? Color.inkBlue.opacity(0.1) : Color.clear)
            .help([row.name,row.owner,row.modified].compactMap { $0 }.joined(separator:" · "))
            .contextMenu {
                Button("Open in Google Drive") {
                    if let url = driveFolderURL(row.link) { NSWorkspace.shared.open(url) }
                }
                Button("Copy Folder ID") { copyID(row.link) }
            }
    }
}
