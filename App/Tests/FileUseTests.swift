// SPDX-License-Identifier: GPL-3.0-only
#if FYLSYNC_TESTS
import Foundation
import Darwin

// A second process holds real descriptors but never modifies the test files.
final class FileHolder {
    let process = Process()
    private let input = Pipe()
    init(_ path: URL, flags: Int32) throws {
        let ready = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--hold-file", path.path, String(flags)]
        process.standardInput = input
        process.standardOutput = ready
        try process.run()
        guard ready.fileHandleForReading.readData(ofLength: 1) == Data([1]) else {
            throw FylSyncError("Test fixture failed to open its file")
        }
    }
    func close() {
        guard process.isRunning else { return }
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
    deinit { close() }
    static func serve() {
        let fd = open(CommandLine.arguments[2], Int32(CommandLine.arguments[3])!)
        guard fd >= 0 else { exit(2) }
        FileHandle.standardOutput.write(Data([1]))
        _ = FileHandle.standardInput.readData(ofLength: 1)
        Darwin.close(fd)
        exit(0)
    }
}

extension ModelTests {
    static func waitForCheck(_ model: FylSyncModel) async throws {
        let start = Date()
        while model.checkingUse {
            guard Date().timeIntervalSince(start) < 10 else { throw FylSyncError("File-use check timed out") }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    static func testFileUse(_ root: URL) async throws {
        try check(FileUse.isSystemIndexer(path: "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Support/mdworker_shared"),
                  "system metadata reader ignored")
        try check(!FileUse.isSystemIndexer(path: "/Applications/Editor.app/Contents/MacOS/mdworker_shared"),
                  "process name alone never exempts a reader")
        let fm = FileManager.default
        let left = root.appendingPathComponent("Use Left")
        let right = root.appendingPathComponent("Use Right")
        for folder in [left,right] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        let path = "Take 01.project", source = left.appendingPathComponent(path), dest = right.appendingPathComponent(path)
        let other = root.appendingPathComponent(path)
        try Data("unrelated".utf8).write(to: other)
        try Data("first".utf8).write(to: source)
        let job = Job(name: "Use test", local: left.path, remote: right.path, isDrive: false, settings: SyncSettings(vaultMode: .full))
        let model = FylSyncModel(demo: false)
        model.addOrRename(job)
        let copy = try await preview(model)
        let targets = UsageTarget.sync(copy, [:])
        try check(targets.count == 1 && !targets[0].changesFile, "new copy only needs to check the local source")
        var skipped = copy
        skipped.select(.none)
        try check(UsageTarget.sync(skipped, [:]).isEmpty, "unchecked file ignored")
        let unrelated = try FileHolder(other, flags: O_RDWR)
        let folder = try FileHolder(left, flags: O_RDONLY)
        let observer = try FileHolder(source, flags: O_EVTONLY)
        let reader = try FileHolder(source, flags: O_RDONLY)
        defer { unrelated.close(); folder.close(); observer.close(); reader.close() }
        let own = try FileHandle(forUpdating: source)
        defer { try? own.close() }
        try check(try !FileUse.scan(targets).needsReview, "unrelated writer, directory, self, event-only and source reader ignored")
        let changing = [UsageTarget(url: source, label: path, changesFile: true)]
        let reads = try FileUse.scan(changing)
        let link = root.appendingPathComponent("Linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        try check(try !FileUse.scan([UsageTarget(url:link, label:"ignored", changesFile:true)]).needsReview, "skip symlinks")
        let repeated = Array(repeating: changing[0], count: 3_000)
        try check(try FileUse.scan(repeated) == reads, "repeated targets in a large review do not duplicate warnings")
        try check(reads.matches.count == 1 && reads.matches.first?.pid == reader.process.processIdentifier &&
                  reads.matches.first?.writable == false, "reader of destructive destination detected")
        let writer = try FileHolder(source, flags: O_RDWR)
        defer { writer.close() }
        let writes = try FileUse.scan(targets)
        let driveUpload = Job(name: "Upload", local: left.path, remote: "project", isDrive: true)
        let uploadPlan = Plan(job: driveUpload, changes:copy.changes, local:copy.local, remote:[:],token:"",initial:true)
        let uploadReport = try FileUse.scan(UsageTarget.sync(uploadPlan, [:]))
        try check(uploadReport.matches.count == 1 && uploadReport.matches.first?.pid == writer.process.processIdentifier &&
                  uploadReport.matches.first?.file == path && uploadReport.matches.first?.writable == true,
                  "Drive upload source detects writer with a project-relative name")
        try check(writes.matches.count == 1 && writes.matches.first?.pid == writer.process.processIdentifier &&
                  writes.matches.first?.writable == true, "writer of selected source detected")
        try check(try FileUse.scan(changing).fileCount == 1 && FileUse.scan(changing).matches.count == 2,
                  "two processes on one file")
        try check(!writes.covered(by: reads) && !FileUseReport(unavailable:true).covered(by: writes), "new warnings need a decision")
        do { _ = try FileUse.scan(targets, cancelled: { true }); throw FylSyncError("File-use cancellation ignored") }
        catch is CancellationError {}
        var drive = job
        drive.isDrive = true
        drive.remote = "project"
        let stamp = copy.local[path]!
        let downloads = (0..<372).map { Change(path:"sample-\($0)",action:.download,local:nil,remote:stamp) }
        let empty = Plan(job:drive,changes:downloads,local:[:],remote:[:],token:"",initial:true)
        try check(UsageTarget.sync(empty, [:]).isEmpty, "empty-folder Drive download never needs a process check")
        func risks(_ action: Action, _ choice: Resolution = .keepBoth, moving: Bool = false) -> [UsageTarget] {
            let change = Change(path:path, action:action, local:stamp, remote:stamp,
                                moveFrom:moving ? "old" : nil, moved:moving ? stamp : nil)
            return UsageTarget.sync(Plan(job:job, changes:[change], local:[:], remote:[:], token:"", initial:false), [path:choice])
        }
        try check(risks(.conflict,.keepRemote).map(\.changesFile) == [true,false], "conflict uses opposite source")
        try check(risks(.conflict,.keepBoth).map(\.changesFile) == [false,true], "keep both protects existing destination")
        try check(risks(.deleteLocal).first?.changesFile == true && risks(.deleteRemote).last?.changesFile == true, "deletions protected")
        let move = risks(.download,moving:true)
        try check(move.first?.url == left.appendingPathComponent("old") && move.map(\.changesFile) == [true,false], "move checks old path")
        model.sheet = .confirm
        model.checkFileUse()
        model.sheet = nil
        try await Task.sleep(nanoseconds: 20_000_000)
        try check(!model.checkingUse && !model.fileUse.needsReview, "cancel discards pending check")
        model.sheet = .confirm
        model.checkFileUse()
        try await waitForCheck(model)
        try check(model.fileUse == writes, "controller lists real holder")
        model.apply()
        try check(!model.busy && !fm.fileExists(atPath:dest.path), "no implicit override")
        writer.close()
        model.checkFileUse()
        try await waitForCheck(model)
        try check(!model.fileUse.needsReview, "check again clears closed file")
        let late = try FileHolder(source, flags: O_WRONLY)
        defer { late.close() }
        model.apply()
        try await settle(model,sheet:.confirm)
        try check(model.fileUse.matches.first?.pid == late.process.processIdentifier &&
                  !fm.fileExists(atPath: dest.path), "final preflight catches newly opened file")
        let prior = model.fileUse
        let second = try FileHolder(source, flags: O_RDWR)
        defer { second.close() }
        model.apply(allowing: prior)
        try await settle(model,sheet:.confirm)
        try check(model.fileUse.matches.count == 2 && !fm.fileExists(atPath:dest.path), "old override cannot bypass a new writer")
        model.apply(allowing: model.fileUse)
        try await settle(model)
        try check(try Data(contentsOf: dest) == Data("first".utf8) && model.completed?.success == true, "explicit sync anyway")
        late.close()
        second.close()
        reader.close()
        model.openVault()
        try await settle(model,sheet:.vault)
        guard let version = model.vault.items.first else { throw FylSyncError("Missing test version") }
        model.reviewRestore(version)
        try await settle(model,sheet:.vault)
        guard let restore = model.restorePlan else { throw FylSyncError("Missing restore") }
        let vaultSource = UsageTarget.restore(restore)[0]
        let vaultHandle = try FileHolder(vaultSource.url,flags: O_WRONLY)
        defer { vaultHandle.close() }
        try check(try FileUse.scan(UsageTarget.restore(restore)).matches.first?.file == vaultSource.label,
                  "open vault source detected")
        vaultHandle.close()
        let editor = try FileHolder(source,flags: O_RDWR)
        defer { editor.close() }
        model.restore(restore)
        try await settle(model,sheet:.vault)
        try check(model.fileUse.needsReview && !fm.fileExists(atPath:restore.url.path), "restore catches writer before copying")
        model.backToVault()
        try check(!model.fileUse.needsReview, "back clears warning")
        model.reviewRestore(version)
        try await settle(model,sheet:.vault)
        model.checkFileUse()
        try await waitForCheck(model)
        model.restore(restore,allowing:model.fileUse)
        try await settle(model)
        try check(try Data(contentsOf:restore.url) == Data(contentsOf:source) && restore.keepsExisting, "restore anyway always keeps original")
        editor.close()
        model.remove()
    }
}
#endif
