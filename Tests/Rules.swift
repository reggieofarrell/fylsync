// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Only for the isolated test directory.")
#endif
import Foundation
import Darwin

@main struct Rules {
    static var assertions = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ title: String) throws {
        guard try condition() else { throw FylSyncError("FAILED: " + title) }
        assertions += 1
    }
    static func reject<T>(_ action: () throws -> T) throws {
        do { _ = try action() } catch { assertions += 1; return }
        throw FylSyncError("An unsafe operation was accepted.")
    }
    static func main() {
        do { try run() } catch { print(error.localizedDescription); exit(1) }
    }
    static func run() throws {
        let root = SyncService.home.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("FylSync-rules-"))
        let fm = FileManager.default
        let quiet: Report = {_,_,_ in}
        func pair() throws -> Job {
            let base = root.appendingPathComponent(UUID().uuidString)
            let l = base.appendingPathComponent("left"), r = base.appendingPathComponent("right")
            for dir in [l,r] { try fm.createDirectory(at:dir, withIntermediateDirectories:true) }
            return Job(name:"Temporary",local:l.path,remote:r.path,isDrive:false,settings:SyncSettings(vaultMode:.full))
        }
        func url(_ dir:String, _ name:String) -> URL { URL(fileURLWithPath:dir).appendingPathComponent(name) }
        func put(_ dir:String,_ name:String,_ text:String) throws {
            let file = url(dir,name)
            try fm.createDirectory(at:file.deletingLastPathComponent(), withIntermediateDirectories:true)
            try Data(text.utf8).write(to:file,options:.atomic)
        }
        func read(_ dir:String,_ name:String) -> String? { try? String(contentsOf:url(dir,name),encoding:.utf8) }
        func inode(_ dir:String,_ name:String) throws -> UInt64 {
            let info = try fm.attributesOfItem(atPath:url(dir,name).path)
            return (info[.systemFileNumber] as! NSNumber).uint64Value
        }
        func plan(_ job:Job) throws -> Plan { try SyncService.compare(job,progress:quiet,cancelled:{false}) }
        @discardableResult func apply(_ p:Plan, _ choices:[String:Resolution] = [:]) throws -> URL {
            try SyncService.apply(p,resolutions:choices,progress:quiet,cancelled:{false})
        }
        do {
            let names = [".DocumentRevisions-V100", ".DocumentRevisions-V100-bad-1", ".TemporaryItems",
                         ".Trash", ".VolumeIcon.icns", ".com.apple.timemachine.", ".com.apple.timemachine.supported",
                         ".AppleDouble", ".AppleDB", ".AppleDesktop", "RECYCLER", "RECYCLED", "$RECYCLE.BIN",
                         "System Volume Information", "Thumbs.db", "ehthumbs.db", "desktop.ini"]
            let existing = [".DS_Store", ".localized", ".Spotlight-V100", ".Trashes", ".fseventsd", "Icon\r",
                            "._mix.wav", "_gsdata_", "x.ffs_db", "x.ffs_lock", "x.ffs_tmp"]
            let ordinary = ["_BACKUP", "DISTRIBUTE", ".Trashcan", ".TemporaryItems2", ".VolumeIcon.icns.bak",
                            ".AppleDouble2", ".AppleDB.txt", ".AppleDesktop-x", ".com.apple.timemachine",
                            ".DocumentRevisions-V99", "notes.AppleDB", ".gitignore", "Icon", "Recycler projects",
                            "Recycled Audio", "Thumbs.db.old", "System Volume Information Backup", "desktop.ini.txt",
                            "ehthumbs.dbx", "$RECYCLE.BIN.bak"]
            let job = try pair()
            let filters = Exclusions(job.settings)
            for name in names + existing {
                try expect(ignoreName(name) && ignoreName(name.uppercased()), "built-in name \(name)")
                try reject { try validatePath("nested/" + name + "/file") }
            }
            for name in names {
                let path = "Top/" + name.uppercased() + "/Private/data"
                try expect(filters.excludesSavedPath(name) && filters.excludesSavedPath(path), "previously tracked \(name)")
                try validatePath(path, archived: true)
                try put(job.local, path, "left")
                try put(job.remote, name, "right")
            }
            for invalid in ["../x", "a/.DS_Store", ".fylsync-tmp-x", "a//b", ".Trash/../x"] {
                try reject { try validatePath(invalid, archived: true) }
            }
            for name in ordinary {
                try expect(!ignoreName(name) && !filters.excludesSavedPath("Top/" + name + "/file"), "near match \(name)")
                try put(job.local, name + "/file", "ok")
            }
            // Opening this special item would abort Compare. Skip the parent first.
            try fm.createSymbolicLink(at: url(job.local, "Top/.TRASH/link"), withDestinationURL: root)
            let first = try plan(job)
            try expect(Set(first.changes.map(\.path)) == Set(ordinary.map { $0 + "/file" }), "only ordinary names included by default")
            try apply(first)
            var mirror = job
            mirror.settings.mode = .mirror
            mirror.settings.inclusions = ["**"]
            for reverse in [false, true] {
                mirror.settings.reverse = reverse
                try expect(try plan(mirror).changes.isEmpty, "explicit include cannot mirror metadata")
            }
            for name in names {
                try expect(read(job.remote,name) == "right" && read(job.local,"Top/" + name.uppercased() + "/Private/data") == "left", "existing metadata untouched")
            }
            let disk = try Disk(job.local, cancelled: { false })
            try reject { try disk.restoreDestination(for: "nested/.TemporaryItems/saved") }
            try reject { try disk.restoreDestination(for: "nested/RECYCLER/saved") }
            let pickerRoot = try FilterDraft.root(for: job, right: true)
            var draft = FilterDraft(job.settings)
            try reject { try draft.add([url(job.remote,".VolumeIcon.icns")], in: pickerRoot, match:.path, to:.include) }
            try expect(draft.include.isEmpty && draft.exclude.isEmpty, "built-ins stay separate from editable filters")
        }

        do {
            let commands = ["open", "ShElLExEcUtE", "shell\\explore\\command", "SHELL\\Open\\COMMAND"]
            for key in commands {
                let text = "[AutoRun]\r\n ; comment\r\n\t\(key)  =  placeholder\r\n"
                for encoding in [String.Encoding.utf8, .utf16] {
                    let warning = Autorun.warning(in: text.data(using:encoding)!)
                    try expect(warning?.contains("launch command") == true && warning?.contains("placeholder") == false,
                               "recognize launch key without quoting commands")
                }
            }
            let safe = "[autorun]\r\n;open=example\n#shellexecute=example\nopen=\nicon=picture.ico\nlabel=Open=welcome"
            try expect(Autorun.warning(in:Data(safe.utf8)) == nil, "allow labels, icons, empty keys and comments")
            try expect(Autorun.warning(in:Data([0xff,0xfe,0x00])) != nil &&
                       Autorun.warning(in:Data([0,1,2])) != nil, "malformed and binary autorun")
            let command = "[autorun]\nShellExecute=placeholder"
            let path = "AutoRun.InF"
            var job = try pair()
            for side in [job.local, job.remote] {
                try put(side,path,command)
                try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1700100000)],
                                     ofItemAtPath:url(side,path).path)
            }
            try put(job.local,"Nested/AUTORUN.INF","open=example")
            try put(job.local,"RECYCLER/a.dat","ignored")
            try put(job.remote,"System Volume Information/IndexerVolumeGuid","ignored")
            try put(job.remote,"Media/Thumbs.db","ignored")
            try put(job.local,"Test/autorun.inf.bak",command)
            try put(job.local,"Manual/autorun.inf",safe)
            try put(job.local,"Empty/autorun.inf","")
            try put(job.local,"AtLimit/autorun.inf",String(repeating:"x",count:Autorun.limit))
            try put(job.remote,"Large/autorun.inf",String(repeating:"x",count:Autorun.limit+1))
            let scan = try SyncService.compatibility(job,progress:quiet,cancelled:{false})
            try expect(scan.issues.isEmpty && scan.leftCount == 6 && scan.rightCount == 2, "metadata-only with Windows exclusions")
            var last: ScanStats?
            _ = try SyncService.compare(job,progress:quiet,cancelled:{false},scanning:{ if let s = $0 { last = s } })
            try expect(last?.cached == 0 && last?.checked == 7 && last?.files == 8 && last?.read == last?.toRead,
                       "inspected files counted once and never listed as cache hits")
            for mode in ComparisonMode.allCases {
                job.settings.comparison = mode
                let preview = try plan(job)
                try expect(preview.issues.count == 4 && preview.issues.allSatisfy(\.autorunWarning) &&
                           preview.issues.filter { $0.path == path }.count == 2 && preview.fastMatches[path] == nil,
                           "both matching autoruns flagged in \(mode)")
                try expect(Set(preview.changes.map(\.path)) == ["Test/autorun.inf.bak","Manual/autorun.inf",
                            "Empty/autorun.inf","AtLimit/autorun.inf"], "only safe paths in \(mode)")
            }
            job.settings.comparison = .fast
            try apply(plan(job))
            try expect(read(job.remote,"Manual/autorun.inf") == safe && read(job.remote,"Nested/AUTORUN.INF") == nil &&
                       read(job.local,"Large/autorun.inf") == nil && read(job.local,path) == command &&
                       read(job.remote,path) == command, "sync unrelated changes without modifying either flagged copy")
            try expect(try plan(job).issues.count == 4, "warnings persist after an unrelated sync")
            job.settings.exclusions = ["autorun.inf"]
            try expect(try plan(job).issues.isEmpty, "honor explicit exclusions")
        }
        do {
            var job = try pair()
            let path = "autorun.inf"
            try put(job.local,path,"label=backup")
            try apply(plan(job))
            try put(job.local,"new.txt","ok")
            let reviewed = try plan(job)
            try put(job.remote,path,"open=placeholder")
            try reject { try apply(reviewed) }
            try expect(read(job.remote,"new.txt") == nil, "new launch directive invalidates reviewed sync")
            for mode in [SyncMode.mirror, .update, .twoWay, .custom] {
                job.settings.mode = mode
                for reverse in [false,true] {
                    job.settings.reverse = reverse
                    let preview = try plan(job)
                    try expect(preview.issues.first?.side == .right && preview.issues.first?.autorunWarning == true &&
                               preview.changes.allSatisfy { $0.path != path } && preview.local[path] == nil,
                               "protect both sides from overwrite and delete")
                }
            }
            job.settings = SyncSettings()
            try apply(plan(job))
            try put(job.remote,path,"label=backup")
            try fm.removeItem(at:url(job.local,path))
            try expect(try plan(job).changes.first { $0.path == path }?.action == .deleteRemote,
                       "history survived autorun skip")
        }
        do {
            var job = try pair()
            job.settings.mode = .mirror
            job.settings.comparison = .fast
            let hidden = ["RECYCLER/old/sample.exe", "RECYCLER/old/sample.cpl", "System Volume Information/WPSettings.dat",
                          "System Volume Information/IndexerVolumeGuid", "Plug-Ins/Thumbnails/Thumbs.db"]
            for file in hidden { try put(job.local,file,"fixture") }
            let directive = "[autorun]\r\n" + String(repeating:";padding\r\n",count:1500) + "shell\\Open\\command=placeholder"
            for side in [job.local,job.remote] { try put(side,"autorun.inf",directive) }
            let preview = try plan(job)
            try expect(preview.changes.isEmpty && preview.issues.count == 2 && preview.issues.allSatisfy(\.autorunWarning),
                       "five Windows files excluded and existing autorun flagged twice")
            let inventory = ScanInventory(.left,metadataOnly:false,progress:quiet)
            try reject { try inventory.inspectAutorun("autorun.inf",size:3,token:"t",digest:sha256(Data([1,2,3]))) { Data([4,5,6]) } }
            try reject { try inventory.inspectAutorun("autorun.inf",size:3,token:"t") { Data([1]) } }
            try reject { try inventory.inspectAutorun("autorun.inf",size:3,token:"t") { throw CancellationError() } }
        }
        print("PASS – Windows metadata, autorun text, limits, Fast and cached checks, stale reviews and protected history")

        // Exercise picker selections against a real two-way comparison, including literal glob symbols.
        do {
            var picked = try pair()
            let left = try FilterDraft.root(for: picked, right: false)
            let right = try FilterDraft.root(for: picked, right: true)
            let drive = Job(name: "Test", local: picked.local, remote: "drive-id", isDrive: true)
            try expect(try FilterDraft.root(for: drive, right: true) == left, "Drive always uses the local picker")
            let take = "Sessions/Mix [01] **?.als"
            let folder = "Audio/Drums"
            try put(picked.local, take, "session")
            try put(picked.local, "Sessions/Mix [01] 123.als", "other")
            try put(picked.remote, folder + "/Deep/Kick.wav", "audio")
            try put(picked.remote, folder + "/Scratch.wav", "skip")
            try put(picked.remote, "Other/Drums/Deep/Kick.wav", "outside")
            let file = left.appendingPathComponent(take)
            let drums = right.appendingPathComponent(folder)
            let scratch = drums.appendingPathComponent("Scratch.wav")
            var draft = FilterDraft(picked.settings)
            draft.include = "  *.txt  \n"
            try expect(try draft.add([file, file], in: left, match: .path, to: .include) == 1, "count unique patterns added")
            try expect(try draft.add([file], in: left, match: .path, to: .include) == 0, "report already listed")
            try draft.add([drums], in: right, match: .path, to: .include)
            try draft.add([scratch], in: right, match: .path, to: .exclude)
            try expect(draft.include == "  *.txt  \n/Sessions/Mix \\[01\\] \\*\\*\\?.als\n/Audio/Drums/", "literal selection, duplicate and handwritten rules")
            try expect(draft.exclude == "/Audio/Drums/Scratch.wav", "right-side relative path")
            draft.apply(to: &picked.settings)
            let preview = try plan(picked)
            try expect(Set(preview.changes.map { $0.path }) == [take, folder + "/Deep/Kick.wav"], "picker rules on both sides")
            try apply(preview)
            try expect(read(picked.remote,take) == "session" && read(picked.local,folder + "/Deep/Kick.wav") == "audio", "picker sync")
            try expect(read(picked.local,folder + "/Scratch.wav") == nil && read(picked.remote,"Sessions/Mix [01] 123.als") == nil, "literal match protects other files")

            var other = FilterDraft(SyncSettings(exclusions: ["*.asd", "Backup/", "*.WAV"]))
            let backup = left.appendingPathComponent("backup")
            try put(picked.local, "backup/audio.ASD", "metadata")
            try other.add([backup], in: left, match: .name, to: .exclude)
            try other.add([backup.appendingPathComponent("audio.ASD")], in: left, match: .type, to: .exclude)
            try other.add([scratch], in: right, match: .type, to: .exclude)
            try expect(other.exclude == "*.WAV", "preset and manual rule deduplication ignores case")
            try other.add([scratch, drums.appendingPathComponent("Deep/Kick.wav")], in: right, match: .type, to: .include)
            try other.add([drums, scratch], in: right, match: .name, to: .exclude)
            try expect(other.include == "*.wav" && other.exclude == "*.WAV\nDrums/\nScratch.wav", "extension and name generation")

            let sibling = url(picked.local + "-other", "take.wav")
            try put(picked.local + "-other", "take.wav", "outside")
            try put(picked.local, "notes", "no extension")
            try put(picked.local, "space ", "trailing space")
            let link = left.appendingPathComponent("link")
            try fm.createSymbolicLink(at: link, withDestinationURL: right)
            for invalid in [left, sibling, scratch, link, link.appendingPathComponent(folder), left.appendingPathComponent("space "), left.appendingPathComponent("missing")] {
                try reject { try other.add([file, invalid], in: left, match: .path, to: .include) }
            }
            for invalid in [backup, left.appendingPathComponent("notes")] {
                try reject { try other.add([file, invalid], in: left, match: .type, to: .include) }
            }
            try expect(other.include == "*.wav", "a bad selection never partially changes the editor")
            other.include = (1...195).map { "/file\($0)" }.joined(separator:"\n")
            try reject { try other.add([file], in:left, match:.path, to:.include) }
            try expect(other.include.hasSuffix("/file195"), "combined pattern limit preserves edits")
        }
        var filtered = try pair()
        try put(filtered.local,"Songs/Deep/Take1.WAV","audio")
        try put(filtered.local,"Songs/Deep/Take2.wav","skipped")
        try put(filtered.remote,"Songs/Deep/info","notes")
        try put(filtered.remote,"Export/render","render")
        filtered.settings.inclusions = ["Songs/**/take?.wav","/Export/"]
        filtered.settings.exclusions = ["Take2.*"]
        for invalid in ["","/","//","../foo","a**","a//b"] {
            var invalidRule = filtered.settings
            invalidRule.inclusions = [invalid]
            try reject { try invalidRule.validate() }
        }
        try expect(try JSONDecoder().decode(Job.self,from:JSONEncoder().encode(filtered)) == filtered,"filter persistence")
        let firstPass = try plan(filtered)
        try expect(Set(firstPass.changes.map { $0.path }) == ["Songs/Deep/Take1.WAV","Export/render"],"include both directions and exclude wins")
        try apply(firstPass)
        filtered.settings.inclusions = ["*.txt"]
        try fm.removeItem(at:url(filtered.local,"Songs/Deep/Take1.WAV"))
        try put(filtered.local,"read.txt","info")
        try apply(plan(filtered))
        try expect(read(filtered.remote,"Songs/Deep/Take1.WAV") == "audio","hidden deletion protected")
        filtered.settings.inclusions = ["*.wav"]
        try expect(try plan(filtered).changes.first?.action == .deleteRemote,"history preserved on widening filter")
        var job = try pair()
        var legacy = try JSONSerialization.jsonObject(with:JSONEncoder().encode(job)) as! [String:Any]
        legacy["settings"] = nil
        try expect(try JSONDecoder().decode(Job.self,from: JSONSerialization.data(withJSONObject:legacy)) == job,"legacy library")
        job.settings.exclusions = ["*.asd","Backup/","/Private/","Sounds/**/mix?.WAV","temp*","/root-only"]
        try expect(try JSONDecoder().decode(Job.self,from:JSONEncoder().encode(job)) == job,"stored rules")
        for invalid in ["", "/", "a//b", "a/../b", "a\\b", "a**b", "a\nb", "[ab]", "a\\", "a\\.", "a\\***", "a\\[b]"] {
            var settings = job.settings; settings.exclusions = [invalid]
            try reject { try settings.validate() }
        }
        let matcher = Exclusions(job.settings)
        let ignored = ["a.ASD","P/a.asd","P/backup/File","Backup/child/File","Private/secret","Sounds/mixA.wav",
                       "Sounds/a/b/mixx.wav","temp data/secret","root-only"]
        let accepted = ["test.asd2","Backups/a","Backup","P/Private/child","Sounds/b/mix.wav","other/root-only","sounds/a/mix12.wav"]
        for name in ignored { try expect(matcher.excludes(name,false),"excluded "+name) }
        for name in accepted { try expect(!matcher.excludes(name,false),"allowed "+name) }
        for name in ignored { try put(job.local,name,"excluded") }
        try put(job.remote,"P/Backup/only-remote","retained")
        try put(job.local,"export","A")
        try put(job.remote,"inbound","B")
        var p = try plan(job)
        try expect(p.changes.map(\.path) == ["export","inbound"],"pruned both endpoints")
        p.skipped = ["not-in-plan"]
        try reject { try apply(p) }
        p.skipped = Set(p.changes.map(\.path))
        try reject { try apply(p) }
        p.skipped = ["inbound"]
        let vault = try apply(p)
        try expect(read(job.local,"inbound") == nil && read(job.remote,"export") == "A","manual selection")
        try expect(read(vault.path,"Remote/inbound") == nil,"skipped data omitted from recovery")
        let pending = try plan(job)
        try expect(pending.changes.map(\.action) == [.download],"first skipped item remains new")
        try apply(pending)
        try put(job.local,"export","L1")
        try put(job.remote,"inbound","R1")
        p = try plan(job); p.skipped = ["export"]
        try apply(p)
        try put(job.remote,"export","R2")
        p = try plan(job)
        try expect(p.changes.map(\.action) == [.conflict],"skipped history preserved")
        try apply(p,["export":.keepLocal])
        job.settings.exclusions.append("export")
        try fm.removeItem(at:url(job.local,"export"))
        try put(job.local,"other","ok")
        try apply(plan(job))
        try expect(read(job.remote,"export") == "L1","excluded file survived")
        job.settings.exclusions.removeLast()
        try expect(try plan(job).changes.map(\.action) == [.deleteRemote],"reintroduced baseline")
        for mode:SyncMode in [.mirror,.update] {
            for reverse in [false,true] {
                var j = try pair()
                j.settings.mode = mode
                j.settings.reverse = reverse
                let src = reverse ? j.remote : j.local, dst = reverse ? j.local : j.remote
                try put(src,"new","new")
                try put(src,"overwrite","source")
                try put(dst,"overwrite","destination")
                try put(dst,"extra","valuable")
                let first = try plan(j)
                try expect(first.changes.count == (mode == .mirror ? 3 : 2),"mode actions")
                try expect(first.ignoredCount == (mode == .mirror ? 0 : 1),"mode skips")
                let run = try apply(first)
                try expect(read(dst,"new") == "new" && read(dst,"overwrite") == "source","direction and replacement")
                try expect(read(dst,"extra") == (mode == .mirror ? nil : "valuable"),"correct deletion behavior")
                try expect(read(run.path,(reverse ? "Local/" : "Remote/")+"overwrite") == "destination","recoverable overwrite")
                let after = try plan(j)
                try expect(after.changes.isEmpty && !after.initial, "stable after mode")
                j.settings.mode = .twoWay
                try expect(try plan(j).changes.count == (mode == .mirror ? 0 : 1),"ignored did not become agreement")
            }
        }
        for x in CustomRule.allCases {
            for y in CustomRule.allCases {
                for z in CustomRule.allCases {
                    var j = try pair()
                    j.settings.mode = .custom
                    j.settings.leftOnly = x; j.settings.rightOnly = y; j.settings.different = z
                    try put(j.local,"a","left"); try put(j.remote,"b","right")
                    try put(j.local,"c","L"); try put(j.remote,"c","R")
                    let preview = try plan(j)
                    let actions = Dictionary(uniqueKeysWithValues:preview.changes.map{($0.path,$0.action)})
                    func check(_ rule:CustomRule,_ file:String,_ left:Action,_ right:Action) throws {
                        let wanted:Action? = rule == .left ? left : rule == .right ? right : rule == .ask ? .conflict : nil
                        try expect(actions[file] == wanted,"custom "+file)
                    }
                    try check(x,"a",.upload,.deleteLocal)
                    try check(y,"b",.deleteRemote,.download)
                    try check(z,"c",.upload,.download)
                    try apply(preview)
                    let again = try plan(j)
                    try expect(again.changes.isEmpty && again.ignoredCount == [x,y,z].filter({$0 == .skip}).count,"custom convergence")
                }
            }
        }
        let move = try pair()
        try put(move.local,"take.wav","original")
        try apply(plan(move))
        let original = try inode(move.remote,"take.wav")
        try fm.moveItem(at:url(move.local,"take.wav"),to:url(move.local,"renamed.wav"))
        try put(move.local,"pending","different")
        var next = try plan(move)
        try expect(next.changes.first(where:{$0.path == "renamed.wav"})?.moveFrom == "take.wav","single move")
        next.skipped = ["renamed.wav"]
        try apply(next)
        try expect(try inode(move.remote,"take.wav") == original && read(move.remote,"renamed.wav") == nil,"skip both paths")
        next = try plan(move)
        var samples = [TransferStats]()
        let run = try SyncService.apply(next,resolutions:[:],progress:quiet,cancelled:{false},statistics:{samples.append($0)})
        try expect(try inode(move.remote,"renamed.wav") == original && samples.last?.total == 0 &&
                   samples.last?.warning == nil && read(run.path,"Remote/take.wav") == "original","in-place move with backup")
        try put(move.local,"duplicate","original")
        try apply(plan(move))
        try fm.moveItem(at:url(move.local,"duplicate"),to:url(move.local,"new"))
        try expect(try plan(move).changes.allSatisfy{$0.moveFrom == nil},"ambiguous move fallback")
        let statsJob = try pair()
        try Data(repeating:7,count:4*1024*1024+11).write(to:url(statsJob.local,"big"))
        samples = []
        _ = try SyncService.apply(plan(statsJob),resolutions:[:],progress:quiet,cancelled:{false},statistics:{samples.append($0)})
        try expect(samples.count >= 7 && samples.last?.transferred == 4194315 && samples.last?.phase == "Verified","live bytes")
        try expect(samples.contains{$0.bytesPerSecond > 0 && ($0.remainingSeconds ?? 0) > 0 && $0.fileBytes < $0.fileTotal},"speed and ETA")
        var tick = 0.0
        let tracker = TransferMeter(total:100,report:{samples.append($0)},now:{tick})
        tracker.begin("resumed","Uploading",100); tracker.block(20,0); tick = 1; tracker.block(60,40)
        try expect(samples.last?.transferred == 40 && samples.last?.bytesPerSecond == 40 &&
                   samples.last?.remainingSeconds == 1 && samples.last?.total == 80,"resumed position excluded from speed")
        tick = 0
        let grouped = TransferMeter(total: 200, report: { samples.append($0) }, now: { tick })
        grouped.begin("first", "Downloading", 100, lane: 0)
        grouped.block(20, 0, lane: 0)
        tick = 1
        grouped.begin("second", "Downloading", 100, lane: 1)
        grouped.block(30, 0, lane: 1)
        tick = 2
        grouped.block(100, 70, lane: 1)
        try expect(samples.last?.file == "first" && samples.last?.activeFiles == 2 &&
                   samples.last?.bytesPerSecond == 35 && samples.last?.total == 150, "overlapping resume prefixes")
        grouped.end(lane: 1)
        tick = 3
        grouped.block(100, 80, lane: 0)
        grouped.end(lane: 0)
        grouped.finished()
        try expect(samples.last?.transferred == 150 && samples.last?.activeFiles == 0 &&
                   samples.last?.bytesPerSecond == 50, "parallel speed counts wall time once")
        print("PASS – \(assertions) checks for exclusions, migration, selection, shared history, all 64 custom rules, both mirror and update directions, verified moves, speed and ETA.")
    }
}
