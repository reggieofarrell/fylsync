#if FYLSYNC_LAYOUT_TESTS
import AppKit
import SwiftUI

// Render the real SwiftUI views offscreen. No saved pairs or account are opened.
@main @MainActor
struct LayoutTests {
    #if FYLSYNC_TESTS
    // Opt in on a Mac with a desktop. AppKit needs an active window to test clicks.
    // FYLSYNC_SIDEBAR_CLICKS=1 App/Tests/test-layout.sh
    static func testSidebar() throws {
        precondition(SyncService.home.deletingLastPathComponent().lastPathComponent.hasPrefix("FylSync-layout-"))
        let saved = FylSyncModel(demo: false)
        for (index, var pair) in DemoLibrary.jobs.enumerated() {
            if pair.isDrive {
                pair.remote = "folder-\(index)"
                pair.driveAccountID = FylSyncModel.fixture.id
            }
            saved.addOrRename(pair)
        }
        let model = FylSyncModel(demo: false)
        model.simulateFolders { id, _ in DriveChoice(id: id, name: "Original") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 752),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: FylSyncWindow(model: model))
        window.contentView = host
        window.alphaValue = 0.01
        window.makeKeyAndOrderFront(nil)
        func settle() {
            let until = Date(timeIntervalSinceNow: 0.1)
            repeat {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01),
                                               inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            } while Date() < until
            host.layoutSubtreeIfNeeded()
        }
        settle()
        for _ in 0..<15 where !window.isKeyWindow { settle() }
        func table(in view: NSView) -> NSTableView? {
            if let list = view as? NSTableView, list.numberOfRows == model.jobs.count { return list }
            for child in view.subviews {
                if let list = table(in: child) { return list }
            }
            return nil
        }
        guard let list = table(in: host) else { throw FylSyncError("Missing sidebar list") }
        guard window.isKeyWindow else { throw FylSyncError("Sidebar test requires an active window") }
        func click(_ row: Int, x: CGFloat, dy: CGFloat = 0) throws {
            let frame = list.rect(ofRow: row)
            let point = list.convert(NSPoint(x: frame.minX + x, y: frame.midY + dy), to: nil)
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            let down = mouse(.leftMouseDown)
            NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
            window.sendEvent(down)
            settle()
            for _ in 0..<10 where model.checkingFolder { settle() }
            guard list.selectedRow == row, model.selected == model.jobs[row].id else {
                throw FylSyncError("Sidebar click missed row \(row) at x=\(x), dy=\(dy)")
            }
        }
        for x in [CGFloat(65), 25, 170] { // name, icon, trailing space
            try click(1, x:x)
            try click(2, x:x)
        }
        try click(1, x:65, dy:-16)
        try click(0, x:65, dy:16)
        guard model.driveTitle == "Original" else { throw FylSyncError("Drive name not loaded on selection") }
        model.simulateFolders { id, _ in DriveChoice(id: id, name: "Renamed") }
        try click(0, x:65)
        guard model.driveTitle == "Renamed" else { throw FylSyncError("Drive name not refreshed on reselect") }
        print("PASS – nine sidebar clicks across saved local and Drive pairs, including reselect")
    }
    #endif

    static func main() throws {
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: .aqua)
        #if FYLSYNC_TESTS
        if ProcessInfo.processInfo.environment["FYLSYNC_SIDEBAR_CLICKS"] == "1" {
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            app.activate(ignoringOtherApps: true)
            try testSidebar()
        }
        #endif
        let model = FylSyncModel(demo: true)
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FYLSYNC_LAYOUT_DIR"]!)
        func capture<V: View>(_ view: V, _ name: String) throws -> Data {
            let host = NSHostingView(rootView: view.background(Color.canvas))
            host.frame.size = host.fittingSize
            guard host.frame.size.width > 0, host.frame.size.width <= 940,
                  host.frame.size.height > 0, host.frame.size.height <= 710,
                  let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw FylSyncError("Invalid layout for " + name)
            }
            host.cacheDisplay(in: host.bounds, to: image)
            guard let png = image.representation(using:.png, properties:[:]) else { throw FylSyncError("Rendering failed") }
            try png.write(to: directory.appendingPathComponent(name + ".png"), options: .withoutOverwriting)
            return png
        }
        let job = model.job!
        let original = try capture(PairDetail(model:model, job:job).frame(width:910,height:690), "full")
        model.selectChanges(.none)
        let none = try capture(PairDetail(model:model, job:job).frame(width:910,height:690), "none")
        precondition(original != none && model.plan?.selectedCount == 0)
        model.selectChanges(.only(Set(model.plan!.changes.prefix(4).map(\.path))))
        let partial = try capture(PairDetail(model:model, job:job).frame(width:910,height:690), "partial")
        precondition(none != partial && partial != original && model.plan?.selectedCount == 4)
        _ = try capture(PairDetail(model:model, job:job).frame(width:764,height:555), "compact")
        _ = try capture(Confirmation(model:model, plan:model.plan!), "confirm")
        var preferred = job
        preferred.settings.defaultConflictAction = .keepLocal
        _ = try capture(PairSettingsView(model:model, job:preferred), "conflict-settings")
        let sample = model.plan!.changes[0]
        let conflicts = [
            sample,
            Change(path:"Backup/Recent.wav", action:.conflict, local:sample.local, remote:nil),
            Change(path:"Mix/Original.wav", action:.conflict, local:nil, remote:sample.remote),
            Change(path:"Mix/Session.als", action:.conflict, local:sample.local, remote:sample.remote),
            Change(path:"Hidden", action:.conflict, local:sample.local, remote:sample.remote)
        ]
        let pending = Plan(job:preferred,changes:conflicts,local:[:],remote:[:],token:"demo",initial:false)
        let batch = ConflictBatch(plan: pending, visible:Set(conflicts.dropLast().map(\.path)), resolutions:[:])!
        _ = try capture(ConflictReview(model:model, batch:batch, choices:[.both:.keepRemote,.localOnly:.keepRemote,.remoteOnly:.keepLocal]), "conflict-review")
        model.reviewConflicts(visible: [sample.path])
        model.resolveConflicts(model.conflictBatch!.id, choices:[.both:.keepLocal])
        _ = try capture(PairDetail(model:model, job:job).frame(width:764,height:555), "conflict-undo")
        model.undoBatch()
        let usage = FileUseReport(matches: [
            .init(pid: 100, app: "Audio Editor", file: "Samples/Imported/Session audio.wav", writable: true),
            .init(pid: 101, app: "Preview", file: "Reference sheet.pdf", writable: false),
            .init(pid: 100, app: "Audio Editor", file: "Mix.project", writable: true)
        ])
        model.sampleFileUse(usage)
        _ = try capture(Confirmation(model:model, plan:model.plan!), "in-use")
        model.sampleFileUse(FileUseReport())
        var custom = job
        custom.settings.mode = .custom
        custom.settings.keepRuns = 10
        custom.settings.exclusions = ["Backup/", "*.asd", "**/*.tmp"]
        _ = try capture(PairSettingsView(model:model, job: custom), "settings")
        _ = try capture(PairSettingsView(model:model, job: custom, section:.exclusions), "exclusions")
        let report = CompatibilityReport(leftCount: 254, rightCount: 250, issues: [
            ScanIssue(side:.left, path:"_BACKUP/Documents : Pro Tools/Links", reason:"Symbolic link. Only ordinary files are supported."),
            ScanIssue(side:.right, path:"Sessions/Notes", reason:"This Google document or shortcut has no directly downloadable file."),
            ScanIssue(side:.both, path:"Audio/Take.wav", reason:"Names differ only in case, spacing or Unicode spelling.")
        ], metadataOnly: true)
        _ = try capture(CompatibilityView(job:job, report:report, done:{}), "compatibility")
        _ = try capture(CompatibilityView(job:job, report:CompatibilityReport(leftCount:12, rightCount:14, issues:[], metadataOnly:true), done:{}), "compatible")
        let whole = Job(name: "Studio", local: "/Volumes/Studio Projects", remote: "/Volumes/Backup/Studio Projects", isDrive: false)
        _ = try capture(WholeDriveWarning(job: whole, comparing: true, cancel: {}, confirm: {}), "whole-drive")
        _ = try capture(BuiltInExclusionsView(), "built-in-exclusions")
        let warning = ScanIssue(side:.left, path:"autorun.inf",
                                reason:Autorun.warning(in:Data("open=example".utf8))!, autorunWarning:true)
        let warnings = CompatibilityReport(leftCount:250, rightCount:250, issues:[warning] + report.issues, metadataOnly:false)
        _ = try capture(CompatibilityView(job:whole, report:warnings, done:{}), "autorun")
        _ = try capture(SkippedItemsWarning(issues:warnings.issues).frame(width:380), "autorun-banner")
        var local = DemoLibrary.jobs[1]
        local.settings.inclusions = ["/Sessions/Take 1.wav", "/Bounces/"]
        local.settings.exclusions = ["*.tmp", "/Scratch/"]
        local.settings.comparison = .fast
        _ = try capture(PairSettingsView(model:model, job:local, section:.comparison), "comparison-settings")
        _ = try capture(PairSettingsView(model:model, job:job, section:.comparison), "comparison-drive")
        let scanStats = ScanStats(side:.right, file:"Recordings/Live : Set/Session.wav", files:74635, bytes:1798348824576,
                                  cached:42121, matched:6000, checked:11021, toCheck:26514, read:185992000000,
                                  toRead:400000000000, rate:870900000, filesPerSecond:3100, remaining:246, stage:.hashing, fraction:0.51)
        let progressModel = FylSyncModel(demo:true)
        progressModel.select(DemoLibrary.jobs[1].id)
        _ = try capture(ComparisonReadout(stats:scanStats, job:local).frame(width:580), "comparing")
        let listing = WorkStatus(operation:"Comparing folders", detail:"Checking this Mac",
                                 scan:ScanStats(file:"Recordings/Mix.wav", files:2500, bytes:42500000000, filesPerSecond:4200, stage:.listing))
        _ = try capture(WorkProgress(model:progressModel,status:listing).frame(width:700,height:360), "listing")
        let estimated = ScanStats(side:.right, file:"Sessions/Album/Audio Files/Recording 01.wav",
                                  files:92000, bytes:1100000000000, filesPerSecond:4200,
                                  stage:.listing, fraction:0.48, expectedFiles:144000, listingRemaining:12.4)
        _ = try capture(ComparisonReadout(stats:estimated, job:local).frame(width:580), "estimated")
        let planning = ScanStats(files:144000, bytes:2500000000000, cached:24000, matched:120000,
                                 stage:.comparing, fraction:0.97, compared:66000, paths:72000)
        _ = try capture(ComparisonReadout(stats:planning, job:local).frame(width:580), "planning")
        _ = try capture(PairSettingsView(model:model, job:local, section:.exclusions), "local-filters")
        _ = try capture(PairSettingsView(model:model, job: custom, section:.vault), "retention")
        custom.settings.vaultMode = .off
        _ = try capture(PairSettingsView(model:model, job: custom, section:.vault), "vault-off")
        custom.settings.vaultMode = .full
        custom.settings.keepDays = 30
        custom.settings.maxVaultBytes = 5_000_000_000
        custom.settings.vaultLocation = VaultLocation(path:"/Volumes/Studio/Recovery", identity:"sample")
        _ = try capture(PairSettingsView(model:model, job: custom, section:.vault), "vault-full")
        let stats = TransferStats(file:"Project/Samples/Recorded/take-01.wav", activeFiles:4, fileBytes:7_500_000,
            fileTotal:16_000_000, transferred:710_000_000, total:1_000_000_000, bytesPerSecond:3_900_000, remainingSeconds:74, phase:"Upload")
        let work = WorkStatus(operation:"Syncing folders", detail:"Applying changes · 12 of 24", statistics:stats)
        _ = try capture(WorkProgress(model:model,status:work).frame(width:700,height:360), "progress")
        let account = DriveAccount(permissionID: "test", name: "Studio Test", email: "studio@example.org", photo: nil)
        model.sampleAccount(nil)
        let initial = try capture(DriveSettings(model:model), "setup")
        // A leftover client file from an earlier release must never bypass the wizard.
        #if FYLSYNC_TESTS
        let home = SyncService.home
        precondition(home.deletingLastPathComponent().lastPathComponent.hasPrefix("FylSync-layout-"))
        let oldClient = home.appendingPathComponent("Configuration/GoogleDesktop.json")
        try FileManager.default.createDirectory(at: oldClient.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fixture = Data(#"{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"sample"}}"#.utf8)
        try fixture.write(to: oldClient, options: .withoutOverwriting)
        let withLegacyFile = try capture(DriveSettings(model:model), "setup-legacy-file")
        let unchanged = try Data(contentsOf: oldClient)
        precondition(initial == withLegacyFile && unchanged == fixture, "Legacy file changed the setup screen or was modified")
        #endif
        let sampleDesktop = GoogleClient(client_id: "sample.apps.googleusercontent.com", client_secret: "sample")
        let file = DesktopClientFile(client: sampleDesktop, projectID: "personal-mode-app-123456")
        let missing = DesktopClientFile(client: sampleDesktop, projectID: nil)
        func wizard(_ step: PersonalSetup, _ name: String) throws {
            _ = try capture(PersonalSetupView(model: model, step: .constant(step), leave: {})
                .padding(23).frame(width: 540), name)
        }
        try wizard(.choose, "personal-import")
        try wizard(.enable(file), "personal-drive")
        try wizard(.enable(missing), "personal-picker")
        try wizard(.review(file), "personal-signin")
        model.driveError = "Google refused Drive access. Check that the Drive API is enabled for this project and your account has access. If you just enabled it, wait a moment and try again."
        try wizard(.review(file), "personal-retry")
        model.driveError = nil
        model.sampleAccount(account, expired:true)
        _ = try capture(DriveSettings(model:model), "expired")
        model.sampleAccount(account)
        _ = try capture(DriveSettings(preview:model), "advanced")
        _ = try capture(PairEditor(model:model), "new")
        model.simulateAccounts([account.login,FylSyncModel.fixture])
        _ = try capture(DriveSettings(model:model), "accounts")
        _ = try capture(PairEditor(model:model), "new-two-accounts")
        let browser = FolderBrowser()
        browser.sample()
        _ = try capture(DrivePicker(browser:browser,picked:{ _ in }), "picker")
        model.openVault()
        let chosen = model.vault.items.first(where: { $0.deleted })!
        _ = try capture(VaultView(model:model,job:job,selection:chosen.id), "vault")
        model.reviewRestore(chosen)
        _ = try capture(VaultView(model:model,job:job), "restore")
        model.sampleFileUse(usage)
        _ = try capture(VaultView(model:model,job:job), "restore-in-use")
        model.backToVault()
        model.sheet = nil
        app.appearance = NSAppearance(named:.darkAqua)
        _ = try capture(PairDetail(model:model, job:job).frame(width:910,height:690), "dark")
        _ = try capture(DrivePicker(browser:browser,picked:{ _ in }), "picker-dark")
        model.sampleFileUse(FileUseReport(unavailable:true))
        _ = try capture(Confirmation(model:model, plan:model.plan!), "check-unavailable")
        let count = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".png") }.count
        print("FylSync layout: \(count) sample screens rendered, selection changed")
    }
}
#endif
