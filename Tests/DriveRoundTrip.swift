// SPDX-License-Identifier: GPL-3.0-only
// Real Disk, GoogleDrive, C++ planner, recovery and state. Only HTTP is fake.
import Foundation

#if !FYLSYNC_TESTS || !DRIVE_ROUND_TRIP
#error("Run Tests/drive-roundtrip.sh with a disposable test home.")
#endif

@main struct DriveRoundTrip {
    static func main() throws {
        let fm = FileManager.default
        let temp = SyncService.home.deletingLastPathComponent()
        precondition(temp.lastPathComponent.hasPrefix("Drive-roundtrip-"))
        try testResumeFaults(temp)
        let fake = FixtureDrive()
        fake.items["als"] = nil // Empty shared folder on both pages.
        let link = "https://drive.google.com/drive/folders/shared?resourcekey=key1"

        func client(_ name: String) throws -> Job {
            let folder = temp.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            return Job(name: name, local: folder.path, remote: link, isDrive: true, driveAccountID: sha256(Data(name.utf8)))
        }
        let original = try [client("fixture"), client("collaborator")]
        let jobs = try JSONDecoder().decode([Job].self, from: JSONEncoder().encode(original))
        let a = jobs[0], b = jobs[1]
        var applying: (() -> Void)?
        func session(_ job: Job, scanning: @escaping ScanCallback = { _ in }) throws -> Session {
            let local = try Disk(job.local, cancelled: { false })
            let remote = try GoogleDrive(folder: job.remote, transport: fake, access: { job.name })
            return Session(job, local, remote, { message, _, _ in
                if message.hasPrefix("Applying") { applying?() }
            }, { false }, scanning: scanning)
        }
        func preview(_ job: Job) throws -> Plan { try session(job).compare() }
        @discardableResult func sync(_ plan: Plan) throws -> URL {
            try session(plan.job).execute(plan, [:])
        }
        func check(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
            guard try condition() else { throw FylSyncError("FAILED: " + name) }
        }
        func fails(_ operation: () throws -> Void, _ text: String) throws {
            do { try operation() }
            catch where error.localizedDescription.contains(text) { return }
            throw FylSyncError("Expected refusal: " + text)
        }
        func url(_ job: Job, _ file: String) -> URL { URL(fileURLWithPath: job.local).appendingPathComponent(file) }
        func put(_ job: Job, _ file: String, _ bytes: Data) throws {
            let path = url(job, file)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: path, options: .atomic)
        }
        func read(_ job: Job, _ file: String) throws -> Data { try Data(contentsOf: url(job, file)) }
        let set = "Project/Set.als"
        let sample = "Project/Samples/Imported/Snare's e\u{301}.wav"
        let empty = "Project/Empty"
        let wave = Data((0...255).map { UInt8($0) })
        try check(try preview(a).changes.isEmpty, "empty remote and local")
        try put(a, set, Data([1]))
        try put(a, sample, wave)
        try put(a, empty, Data())
        // Neither side can finish first without meeting the other side.
        let localStarted = DispatchSemaphore(value: 0)
        let driveStarted = DispatchSemaphore(value: 0)
        var waiting = true
        let overlapping = try Disk(a.local, cancelled: {
            if waiting {
                waiting = false
                localStarted.signal()
                return driveStarted.wait(timeout: .now() + 5) == .timedOut
            }
            return false
        })
        let concurrentDrive = try GoogleDrive(folder: link, transport: fake, access: { a.name })
        fake.beforeListing = {
            fake.beforeListing = nil
            try check(localStarted.wait(timeout: .now() + 5) == .success,"overlap local scan and Drive listing")
            driveStarted.signal()
        }
        let concurrentPlan = try Session(a, overlapping, concurrentDrive, { _,_,_ in }, { false }).compare()
        let initial = try preview(a)
        try check(concurrentPlan.token == initial.token && !waiting,"same reviewed snapshots after concurrent scan")
        try check(initial.changes.count == 3 && initial.changes.allSatisfy { $0.action == .upload }, "initial upload")
        try check(fake.writes == 0, "preview never writes")
        var wrong = a
        wrong.name = b.name // Simulate the wrong token under the expected account slot.
        try fails({ _ = try preview(wrong) }, "account is unavailable")
        try fails({ _ = try session(wrong).execute(initial, [:]) }, "account is unavailable")
        try check(fake.writes == 0, "wrong account refused before first transfer")
        try sync(initial)
        var legacy = a
        legacy.driveAccountID = nil
        try check(try SyncService.recordedAccount(legacy) == a.driveAccountID, "recover old account from baseline")
        try check(try SyncService.recordedAccount(b) == nil, "no association inferred from shared URL")
        var subset = b
        subset.settings.inclusions = ["*.WAV"]
        try check(try preview(subset).changes.map { $0.path } == [sample.precomposedStringWithCanonicalMapping], "nested Drive inclusion")
        try check(fake.items.count == 7, "three project folders and three ordinary files under the root")
        let inbound = try preview(b)
        try check(inbound.changes.count == 3 && inbound.changes.allSatisfy { $0.action == .download }, "partner download")
        try sync(inbound)
        try check(try read(b, set) == Data([1]) && read(b, sample) == wave && read(b, empty).isEmpty, "exact files")
        let sampleID = fake.items.values.first { $0.bytes == wave }!.id
        fake.omitted = [sampleID]
        let writesBeforeOmission = fake.writes
        for code in [403, 404, 0] {
            fake.denied[sampleID] = code == 0 ? nil : code
            try fails({ _ = try preview(b) }, "Cannot verify the Drive removal")
            try check(try read(b, sample) == wave && fake.writes == writesBeforeOmission,
                      "invisible original must not become a proposed deletion")
        }
        fake.omitted = []
        try check(try preview(b).changes.isEmpty, "sharing restored without false deletion")
        try put(b, set, Data([2]))
        try sync(preview(b))
        try sync(preview(a))
        try check(try read(a, set) == Data([2]), "return edit")
        try put(a, set, Data([3]))
        let stale = try preview(a)
        try put(b, set, Data([4]))
        try sync(preview(b))
        try fails({ try sync(stale) }, "changed after review")
        let conflict = try preview(a)
        try check(conflict.changes.map(\.action) == [.conflict], "concurrent edits")
        let vault = try sync(conflict)
        try sync(preview(b))
        let copy = "Project/Set (Remote " + sha256(Data([4])).prefix(8) + ").als"
        for job in [a, b] {
            try check(try read(job, set) == Data([3]) && read(job, copy) == Data([4]), "conflict preserves both")
        }
        try check(try Data(contentsOf: vault.appendingPathComponent("Remote/" + set)) == Data([4]), "recovery copy")
        try fm.removeItem(at: url(a, sample))
        let deletion = try preview(a)
        try check(deletion.changes.map(\.action) == [.deleteRemote], "delete preview")
        fake.forbidTrash = true
        try fails({ try sync(deletion) }, "Trash")
        fake.forbidTrash = false
        try sync(preview(a))
        try check(fake.items.values.filter(\.trashed).count == 1, "exactly one Trash item")
        let removePartner = try preview(b)
        try check(removePartner.changes.map(\.action) == [.deleteLocal], "remove on partner")
        applying = { fake.denied[sampleID] = 403 }
        try fails({ try sync(removePartner) }, "Cannot verify the Drive removal")
        try check(try read(b, sample) == wave && fake.denied[sampleID] == 403, "final removal check on permission loss")
        applying = nil
        fake.denied = [:]
        let archive = try sync(preview(b))
        try check(try Data(contentsOf: archive.appendingPathComponent("Local/" + sample)) == wave, "reversible deletion")
        try put(a, set, Data([5]))
        fake.race = true
        try fails({ try sync(preview(a)) }, "Drive changed")
        fake.race = false
        try check(try preview(a).changes.map(\.action) == [.upload], "412 leaves previous history")
        fake.loseNextWrite = true
        try fails({ try sync(preview(a)) }, "response lost")
        let writes = fake.writes
        try check(try SyncService.recordedAccount(legacy) == a.driveAccountID, "baseline and pending agree")
        try fails({ _ = try preview(wrong) }, "account is unavailable")
        try check(fake.writes == writes, "wrong account cannot resume")
        let retry = try preview(a)
        try check(retry.changes.isEmpty && retry.initial && retry.interrupted, "ambiguous success requires new baseline")
        try sync(retry)
        try sync(preview(b))
        try check(try read(b, set) == Data([5]) && fake.writes == writes, "no duplicate write")
        let setID = fake.items.values.first { $0.title == "Set.als" }!.id
        fake.items[setID]!.title = "Renamed.als"
        fake.items[setID]!.version += 1
        for job in [a, b] {
            let rename = try preview(job)
            let previousRequests = fake.mediaRequests
            try check(rename.changes.count == 1 && rename.changes[0].moveFrom == set && rename.changes[0].action == .download,
                      "same Drive ID visible elsewhere in the project")
            try sync(rename)
            try check(fake.mediaRequests == previousRequests, "inbound metadata rename used no media")
            try check(try read(job, "Project/Renamed.als") == Data([5]) && !fm.fileExists(atPath: url(job, set).path),
                      "verified rename preserved on both Macs")
        }
        try check(try preview(a).changes.isEmpty && preview(b).changes.isEmpty, "both clients converge")
        fake.items[setID]!.bytes = Data([6])
        fake.items[setID]!.version += 1
        let staged = try preview(b)
        try check(staged.changes.map(\.action) == [.download], "stage remote edit")
        applying = {
            fake.items[setID]!.bytes = Data([7])
            fake.items[setID]!.version += 1
        }
        try fails({ try sync(staged) }, "Drive changed")
        applying = nil
        try check(try read(b, "Project/Renamed.als") == Data([5]) && fake.items[setID]?.bytes == Data([7]),
                  "remote source changed after staging, both live copies preserved")
        let recover = try preview(b)
        try check(recover.interrupted, "staged source change requires fresh review")
        _ = try session(b).execute(recover, ["Project/Renamed.als": .keepRemote])
        try sync(preview(a))
        try check(try read(a, "Project/Renamed.als") == Data([7]) && read(b, "Project/Renamed.als") == Data([7]),
                  "explicit fresh review recovers the latest version")
        // A local move into another project subfolder uses one metadata
        // change on the existing file ID. Unchecking it excludes BOTH paths.
        let renamed = "Project/Renamed.als"
        let relocated = "Project/Samples/Export/Final.als"
        try fm.createDirectory(at:url(a,relocated).deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.moveItem(at:url(a,renamed),to:url(a,relocated))
        try put(a,"small-file",Data([14,15]))
        var partialMove = try preview(a)
        try check(partialMove.changes.first(where:{$0.path == relocated})?.moveFrom == renamed, "outgoing move")
        partialMove.skipped = [relocated]
        try sync(partialMove)
        try check(fake.items[setID]?.title == "Renamed.als", "move skipped as a unit")
        let retryMove = try preview(a)
        let requests = fake.mediaRequests
        try check(retryMove.changes.count == 1 && retryMove.changes[0].moveFrom == renamed, "skipped move preserved")
        var stats = [TransferStats]()
        _ = try session(a).execute(retryMove,[:],statistics:{ stats.append($0) })
        try check(fake.mediaRequests == requests && fake.items[setID]?.title == "Final.als" &&
                  stats.last?.total == 0 && stats.last?.warning == nil, "metadata-only outbound move retained identity")
        let next = try preview(b)
        try check(next.changes.first(where:{$0.path == relocated})?.moveFrom == renamed, "partner incoming move")
        try sync(next)
        try check(try read(b,relocated) == Data([7]) && preview(b).changes.isEmpty, "cross-folder move converged")
        // Saved preferences influence the suggested action, never the
        // classification. An explicit choice for a single path still wins.
        for (index, preference) in [Resolution.keepLocal, .keepRemote].enumerated() {
            var preferred = a
            preferred.settings.defaultConflictAction = preference
            let localBytes = Data([UInt8(21 + index)]), driveBytes = Data([UInt8(31 + index)])
            for path in [relocated, "small-file"] {
                try put(a, path, localBytes)
                try put(b, path, driveBytes)
            }
            try sync(preview(b))
            let conflicts = try preview(preferred)
            try check(conflicts.changes.count == 2 && conflicts.changes.allSatisfy { $0.action == .conflict },
                      "Drive preferences preserve both conflict rows")
            let override: Resolution = preference == .keepLocal ? .keepRemote : .keepLocal
            _ = try session(preferred).execute(conflicts,[relocated:override])
            try sync(preview(b))
            for client in [a,b] {
                try check(try read(client,relocated) == (preference == .keepLocal ? driveBytes : localBytes) &&
                          read(client,"small-file") == (preference == .keepLocal ? localBytes : driveBytes),
                          "per-file override and saved Drive preference converge")
            }
        }
        print("PASS – both Drive conflict preferences with a per-file override")
        var filtered = a
        filtered.settings.exclusions = ["*.asd", "Backup/"]
        try put(filtered, "ignored.asd", Data([1]))
        try put(filtered, "Project/Backup/hidden.als", Data([2]))
        try check(try preview(filtered).changes.isEmpty,"local exclusions")
        try put(b,"Project/Backup/remote-only.als",Data([10]))
        try sync(preview(b))
        try check(try preview(filtered).changes.isEmpty,"Drive exclusions")
        let skipped = [".DocumentRevisions-V100-bad-1", ".TemporaryItems", ".TRASH", ".VolumeIcon.icns",
                       ".com.apple.TimeMachine.supported", ".AppleDouble", ".AppleDB", ".AppleDesktop",
                       "RECYCLER", "recycled", "$Recycle.Bin", "System Volume Information", "THUMBS.DB", "ehthumbs.db", "Desktop.ini"]
        for (i, name) in skipped.enumerated() {
            let id = "metadata\(i)"
            let folder = ![".VolumeIcon.icns","THUMBS.DB","ehthumbs.db","Desktop.ini"].contains(name)
            fake.items[id] = .init(id: id, parent: "shared", title: name, bytes: folder ? nil : Data([9]))
            if folder {
                // Even malformed descendants must never be visited.
                fake.items[id + "child"] = .init(id: id + "child", parent: id, title: "invalid/name", bytes: Data([9]))
            }
            try put(filtered, "Project/\(name)/ignored", Data([3]))
        }
        let beforeMetadata = fake.mediaRequests
        try check(try preview(filtered).changes.isEmpty && fake.mediaRequests == beforeMetadata, "no transfers of built-in metadata")
        fake.items["near"] = .init(id: "near", parent: "shared", title: ".Trash-notes", bytes: Data([4]))
        let nearby = try preview(filtered)
        try check(nearby.changes.map(\.path) == [".Trash-notes"], "similar Drive filename still visible")
        try sync(nearby)
        try check(try read(filtered,".Trash-notes") == Data([4]) && preview(filtered).changes.isEmpty, "regular Drive file synchronized")
        for i in skipped.indices {
            try check(fake.items["metadata\(i)"]?.trashed == false, "ignored Drive item untouched")
        }
        print("PASS – metadata moves in both directions without media transfer, compound selection, Drive filters")
        let special = "Documents : Pro Tools/Mix : O'Neil\\session.ptx"
        try put(filtered,special,Data([9,8,7]))
        try sync(preview(filtered))
        try sync(preview(b))
        try check(try read(b,special) == Data([9,8,7]), "literal names round trip through Drive")
        try put(filtered,"Blocked/track",Data([3]))
        try sync(preview(filtered))
        let blocked = fake.items.values.first { $0.title == "Blocked" }!.id
        fake.inaccessible = [blocked]
        fake.items["native"] = .init(id:"native", parent:"shared", title:"Notes", bytes:Data())
        fake.native = ["native"]
        fake.items["slash"] = .init(id:"slash", parent:"shared", title:"Folder/Bad", bytes:Data([0]))
        for key in ["dupe1","dupe2"] {
            fake.items[key] = .init(id:key, parent:"shared", title:"same", bytes:Data([1]))
        }
        try put(filtered,"Notes",Data([1]))
        try put(filtered,"same",Data([0]))
        try put(filtered,"Blocked/track",Data([4]))
        try put(filtered,"Folder/Bad",Data([0]))
        try put(filtered,"safe",Data([6]))
        let reads = fake.mediaRequests, beforeScanWrites = fake.writes
        fake.noChecksum = true
        let report = try session(filtered).compatibility()
        fake.noChecksum = false
        try check(Set(report.issues.map(\.path)) == ["Notes","Blocked","Folder/Bad","same"] &&
                  fake.mediaRequests == reads && fake.writes == beforeScanWrites,"read-only metadata scan with missing Drive checksums")
        let allowed = try preview(filtered)
        try check(allowed.changes.map(\.path) == ["safe"] && allowed.issues == report.issues,"Drive protected paths")
        try sync(allowed)
        fake.inaccessible = []
        let resumed = try preview(filtered)
        try check(resumed.changes.map(\.path) == ["Blocked/track"] && resumed.changes.first?.action == .upload,
                  "Drive history retained through inaccessible subtree")
        fake.noChecksum = true
        var strict = filtered
        strict.settings.comparison = .full
        let startReads = fake.mediaRequests
        var samples = [ScanStats]()
        let strictPreview = try session(strict, scanning: { if let s = $0 { samples.append(s) } }).compare()
        let measured = samples.last
        let fractions = samples.compactMap { $0.fraction }
        try check(fractions == fractions.sorted() && fractions.last == 1 &&
                  fractions.dropLast().allSatisfy { $0 < 1 } && samples.first?.expectedFiles != nil &&
                  measured?.stage == .complete && measured?.files == samples.first?.expectedFiles,
                  "parallel Drive discovery, fallback hashing and comparison share one progress bar")
        // The three local counterparts are read before the remote issues are
        // known. Count the work, but keep those paths out of the plan.
        let protectedCopies = ["Notes", "Folder/Bad", "same"]
        try check(Set(strictPreview.issues.map(\.path)) == Set(protectedCopies) &&
                  protectedCopies.allSatisfy { strictPreview.local[$0] == nil } &&
                  measured?.files == strictPreview.leftCount + strictPreview.rightCount + protectedCopies.count,
                  "scanned files include three local counterparts of skipped Drive items")
        let localBytes = strictPreview.local.values.reduce(Int64(0)) { $0 + $1.size }
        try check((measured?.read ?? 0) > localBytes && measured?.read == measured?.toRead,
                  "progress accounts for streamed Drive hashes")
        let coldReads = fake.mediaRequests
        try check(coldReads > startReads, "full refresh of missing server checksums")
        let hit = try preview(filtered)
        try check(hit.remote == strictPreview.remote && fake.mediaRequests == coldReads, "unchanged Drive version reused")
        let changedID = fake.items.values.first { $0.title == "safe" }!.id
        fake.items[changedID]!.version += 1
        _ = try preview(filtered)
        try check(fake.mediaRequests == coldReads + 1, "changed Drive version invalidates fallback")
        fake.noChecksum = false
        print("PASS – Drive missing-checksum fallback cache, full refresh and revision invalidation")
        let id = "autorunItem"
        fake.items[id] = .init(id:id, parent:"shared", title:"AuToRun.inf", bytes:Data("Open=example".utf8))
        let start = fake.mediaRequests
        let metadataOnly = try session(filtered).compatibility()
        try check(!metadataOnly.issues.contains(where:\.autorunWarning) && fake.mediaRequests == start,
                  "no autorun media on metadata-only Drive scan")
        for mode in [filtered, strict, filtered] {
            let unsafe = try preview(mode)
            try check(unsafe.issues.first?.autorunWarning == true && unsafe.issues.first?.side == .right &&
                      unsafe.remote["AuToRun.inf"] == nil && !unsafe.changes.contains { $0.path == "AuToRun.inf" },
                      "Drive launch directive takes priority over ordinary issues")
        }
        try check(fake.mediaRequests == start + 3, "one bounded inspection per comparison even with server hash")
        fake.items[id]!.version += 1
        fake.items[id]!.bytes = Data(repeating:65,count:Autorun.limit + 1)
        try check(try preview(filtered).issues.first?.autorunWarning == true && fake.mediaRequests == start + 3,
                  "oversize rejected without downloading")
        fake.items[id]!.version += 1
        fake.items[id]!.bytes = Data("label=Audio".utf8)
        let cleanAutorun = try preview(filtered)
        try check(cleanAutorun.changes.contains { $0.path == "AuToRun.inf" && $0.action == .download },
                  "benign Drive label eligible")
        try sync(cleanAutorun)
        try check(try read(filtered,"AuToRun.inf") == Data("label=Audio".utf8), "benign Drive file verified")
        print("PASS – Drive autorun checks and metadata-only scan")
        fake.partial = true
        try fails({ _ = try session(filtered).compatibility() }, "incomplete")
        fake.partial = false
        print("PASS – read-only Drive compatibility, protected subtrees, native documents, duplicate titles, slashes, escaped names, retained history")
        print("Drive round trip passed — two client histories, nested files, empty files, conflicts, revocation, omitted items, verified renames, Trash, stale previews, HTTP 412 and lost response recovery")
    }
}
