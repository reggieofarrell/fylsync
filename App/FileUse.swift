// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Darwin
import Foundation

// Only local paths touched by this review. No reads of project contents or
// directory walks. A new download into an empty folder has no local inputs.
struct UsageTarget: Hashable {
    let url: URL
    let label: String
    let changesFile: Bool

    static func sync(_ plan: Plan, _ choices: [String: Resolution]) -> [UsageTarget] {
        var targets = [UsageTarget]()
        let job = plan.job
        func add(_ left: Bool, _ path: String, changesFile: Bool) {
            if !left && job.isDrive { return }
            let root = left ? job.local : job.remote
            let title = left ? job.leftTitle : job.rightTitle
            targets.append(UsageTarget(url: URL(fileURLWithPath: root).appendingPathComponent(path),
                                       label: job.isDrive ? path : title + " · " + path, changesFile: changesFile))
        }
        for change in plan.changes where !plan.skipped.contains(change.path) {
            let action = change.effective(change.resolution(in: job, overrides: choices))
            if let old = change.moveFrom {
                add(action == .download, old, changesFile: true)
                add(action == .upload, change.path, changesFile: false)
                continue
            }
            if change.local != nil {
                add(true, change.path, changesFile: action == .download || action == .deleteLocal)
            }
            if change.remote != nil {
                add(false, change.path, changesFile: action == .upload || action == .deleteRemote)
            }
        }
        return targets
    }

    static func restore(_ preview: RestorePlan) -> [UsageTarget] {
        let item = preview.item
        let source = SyncService.vault(for: preview.job).appendingPathComponent(item.run).appendingPathComponent(item.key)
        var result = [UsageTarget(url: source, label: "Version Vault · " + item.path, changesFile: false)]
        // Restore never overwrites. Warn if the current version is being edited,
        // but don't treat a reader of the preserved original as a conflict.
        if preview.keepsExisting {
            result.append(UsageTarget(url: URL(fileURLWithPath: preview.job.local).appendingPathComponent(item.path),
                                      label: preview.job.leftTitle + " · " + item.path, changesFile: false))
        }
        return result
    }
}

struct FileUseReport: Error, Equatable {
    struct Match: Hashable {
        let pid: pid_t
        let app: String
        let file: String
        let writable: Bool
    }
    var matches = Set<Match>()
    var unavailable = false
    var needsReview: Bool { unavailable || !matches.isEmpty }
    var fileCount: Int { Set(matches.map(\.file)).count }
    func covered(by previous: FileUseReport) -> Bool {
        (!unavailable || previous.unavailable) && matches.isSubset(of: previous.matches)
    }
}

enum FileUse {
    // Compare device and inode, not path prefixes. Never request the paths
    // of unrelated open files. Process visibility is limited by macOS.
    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    static func scan(_ targets: [UsageTarget], cancelled: Cancelled = { false }) throws -> FileUseReport {
        var wanted = [Identity: UsageTarget]()
        for target in targets {
            if cancelled() { throw CancellationError() }
            var s = stat()
            guard lstat(target.url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { continue }
            wanted[Identity(device: s.st_dev, inode: s.st_ino)] = target
        }
        guard !wanted.isEmpty else { return FileUseReport() }
        let estimate = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard estimate > 0 else { return FileUseReport(unavailable: true) }
        var pids = [pid_t](repeating: 0, count: Int(estimate)/MemoryLayout<pid_t>.stride + 128)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0 else { return FileUseReport(unavailable: true) }
        var report = FileUseReport()
        var inspected = false
        let stride = MemoryLayout<proc_fdinfo>.stride
        var handles = [proc_fdinfo](repeating: proc_fdinfo(), count: 128)
        for pid in pids.prefix(Int(bytes)/MemoryLayout<pid_t>.stride) where pid > 0 && pid != getpid() {
            if cancelled() { throw CancellationError() }
            // Processes can close descriptors or exit at any point. An individual
            // access denial is expected for protected services.
            let length = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard length > 0 else { continue }
            let capacity = min(1_048_576, Int(length)/stride + 32)
            if handles.count < capacity { handles = Array(repeating: proc_fdinfo(), count: capacity) }
            let used = handles.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            guard used > 0 else { continue }
            inspected = true
            var name: String?
            var reads = Set<String>(), writes = Set<String>()
            for entry in handles.prefix(Int(used)/stride) where entry.proc_fdtype == PROX_FDTYPE_VNODE {
                if cancelled() { throw CancellationError() }
                var file = vnode_fdinfo()
                let size = Int32(MemoryLayout<vnode_fdinfo>.size)
                guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDVNODEINFO, &file, size) == size else { continue }
                let flags = file.pfi.fi_openflags
                guard flags & UInt32(O_EVTONLY) == 0 else { continue }
                let info = file.pvi.vi_stat
                let key = Identity(device: dev_t(bitPattern: info.vst_dev), inode: info.vst_ino)
                guard let target = wanted[key] else { continue }
                let writer = flags & UInt32(FWRITE) != 0
                guard writer || (target.changesFile && flags & UInt32(FREAD) != 0) else { continue }
                if !writer && isSystemIndexer(pid) { continue }
                if name == nil { name = processName(pid) }
                if writer { writes.insert(target.label) } else { reads.insert(target.label) }
            }
            if let name {
                for path in reads.union(writes) {
                    report.matches.insert(.init(pid: pid, app: name, file: path, writable: writes.contains(path)))
                }
            }
        }
        report.unavailable = !inspected
        return report
    }

    private static func processName(_ pid: pid_t) -> String {
        if let name = NSRunningApplication(processIdentifier: pid)?.localizedName, !name.isEmpty { return name }
        var name = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &name, UInt32(name.count)) > 0 ? String(cString: name) : "Process \(pid)"
    }

    private static func isSystemIndexer(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return isSystemIndexer(path: String(cString: path))
    }

    static func isSystemIndexer(path executable: String) -> Bool {
        executable.hasPrefix("/System/Library/") &&
            ["mds", "mds_stores", "mdworker", "mdworker_shared"].contains((executable as NSString).lastPathComponent)
    }
}
