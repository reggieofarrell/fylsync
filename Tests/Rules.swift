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
        for invalid in ["", "/", "a//b", "a/../b", "a\\b", "a**b", "a\nb", "[ab]"] {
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
