// FylSync. GPL-3.0. Local files are accessed relative to pinned directories.
// Directory aliases, symlinks, device crossings, resource forks and special files fail closed.
import Foundation
import Darwin
import CryptoKit

private let dirFlags = O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_RDONLY
func posixFailure(_ action: String, _ path: String, _ code: Int32 = errno) -> FylSyncError {
    FylSyncError("\(action) “\(finderPath(path))” — \(String(cString: strerror(code))).",
                 itemOnly: code == EPERM || code == EACCES)
}
final class Descriptor {
    let raw: Int32
    init(_ fd: Int32, _ path: String) throws {
        guard fd >= 0 else { throw posixFailure("Cannot open", path) }
        raw = fd
    }
    deinit { Darwin.close(raw) }
    func info() throws -> stat {
        var s = stat()
        guard fstat(raw, &s) == 0 else { throw posixFailure("Cannot inspect","file") }
        return s
    }
    fileprivate func appendBytes(_ bytes: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            let n = Darwin.write(raw, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw posixFailure("Cannot write", "staged file") }
            offset += n
        }
    }
    func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { try appendBytes($0) }
        guard fsync(raw) == 0 else { throw posixFailure("Cannot flush", "staged file") }
    }
}
private func fileID(_ s: stat) -> String {
    "\(s.st_dev):\(s.st_ino):\(s.st_birthtimespec.tv_sec):\(s.st_birthtimespec.tv_nsec)"
}
private func fileToken(_ s: stat) -> String {
    "\(fileID(s)):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec)"
}
func readNames(_ folder: Descriptor, _ path: String) throws -> [String] {
    let dfd = openat(folder.raw, ".", dirFlags)
    guard dfd >= 0 else { throw posixFailure("Cannot list", path) }
    guard let stream = fdopendir(dfd) else { Darwin.close(dfd); throw posixFailure("Cannot list", path) }
    defer { closedir(stream) }
    var names = [String]()
    while true {
        errno = 0
        guard let entry = readdir(stream) else {
            if errno != 0 { throw posixFailure("Cannot finish listing", path) }
            return names
        }
        let len = Int(entry.pointee.d_namlen)
        let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(len), encoding: .utf8) }
        guard let name else { throw FylSyncError("Found a non-UTF8 name under \(path).", itemOnly: true) }
        if name != "." && name != ".." { names.append(name) }
    }
}
// Recognize mount slots even when disconnected. A leftover directory in /Volumes
// must never be treated as an empty drive.
func volumeSlot(_ path: String) -> Bool {
    let parts = path.split(separator: "/")
    return path.hasPrefix("/") && parts.count == 2 && parts[0].lowercased() == "volumes"
}

func safeRoot(_ path: String, allowVolume: Bool = false) throws -> String {
    guard path.hasPrefix("/"), !path.contains("\0") else { throw FylSyncError("Select an absolute folder path.") }
    let u = URL(fileURLWithPath: path, isDirectory: true)
    guard let absolute = realpath(path,nil) else {
        if volumeSlot(path) && errno == ENOENT {
            throw FylSyncError("The drive at \(path) is disconnected. Reconnect the original drive and compare again.")
        }
        throw posixFailure("Cannot resolve",path)
    }
    defer { free(absolute) }
    guard let resolved = String(validatingUTF8:absolute) else { throw FylSyncError("Folder path is not UTF-8.") }
    // /tmp and /var use the system's /private aliases. Never follow a user-chosen symlink.
    let expected = ["/tmp/", "/var/"].contains(where: { path.hasPrefix($0) }) ? "/private" + u.path : u.path
    let key = foldName(resolved)
    let reserved = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/opt",
                    "/private/etc", "/private/var/db", NSHomeDirectory() + "/Library/Keychains",
                    NSHomeDirectory() + "/.ssh", NSHomeDirectory() + "/.gnupg"].map(foldName)
    guard resolved != "/", key != "/system/volumes/data" else {
        throw FylSyncError("FylSync can’t sync the entire startup disk. Choose a project folder instead.")
    }
    guard resolved == expected else {
        throw FylSyncError("Choose the original folder without symbolic links in its path. Check \(path).")
    }
    guard !volumeSlot(resolved) || allowVolume else {
        throw FylSyncError("Choose a folder inside \(path). An entire external drive requires a confirmed folder pair.")
    }
    guard key != foldName(NSHomeDirectory()),
          !["/users", "/private", "/volumes", "/private/var", "/private/tmp"].contains(key),
          !reserved.contains(where: { key == $0 || key.utf8.starts(with: ($0 + "/").utf8) })
    else { throw FylSyncError("FylSync protects this location. Choose a dedicated project folder instead of \(path).") }
    return resolved
}

struct DiskEntry {
    let token: String
    let size: Int64
    let modified: timespec
    let cacheable: Bool

    init(_ s: stat, started: Int) {
        token = fileToken(s)
        size = s.st_size
        modified = s.st_mtimespec
        // A coarse filesystem can hide another edit in the same clock tick.
        cacheable = s.st_ctimespec.tv_nsec != 0 || s.st_ctimespec.tv_sec < started
    }
    func matches(_ other: DiskEntry) -> Bool {
        size == other.size && modified.tv_sec == other.modified.tv_sec && modified.tv_nsec == other.modified.tv_nsec
    }
}

final class Disk: Endpoint {
    var onChunk: ((Int64) -> Void)?
    var excludes: ((String, Bool) -> Bool)?
    let path: String
    private let root: Descriptor
    private let device: dev_t
    private let rootID: String
    private let cancelled: Cancelled
    let identity: String
    init(_ path: String, allowVolume: Bool = false, cancelled: @escaping Cancelled) throws {
        self.path = try safeRoot(path, allowVolume: allowVolume)
        self.cancelled = cancelled
        root = try Descriptor(open(self.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY), self.path)
        let info = try root.info()
        device = info.st_dev
        rootID = fileID(info)
        // Filesystem device numbers can be assigned anew on reboot. Pin the volume UUID where available.
        let url = URL(fileURLWithPath: self.path, isDirectory: true)
        let values = try url.resourceValues(forKeys: [.volumeUUIDStringKey, .isVolumeKey])
        let vol = values.volumeUUIDString
        if volumeSlot(self.path) || values.isVolume == true {
            guard allowVolume, volumeSlot(self.path), values.isVolume == true else {
                throw FylSyncError("Choose a folder or reconnect the original external drive at \(self.path).")
            }
            let mount = try url.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey, .volumeIsInternalKey,
                .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsRootFileSystemKey, .volumeIsReadOnlyKey])
            // Removable media (including disk images) may have no internal-bus flag.
            let removable = mount.volumeIsInternal == nil && mount.volumeIsEjectable == true && mount.volumeIsRemovable == true
            guard mount.volume?.path == self.path, mount.volumeIsLocal == true,
                  mount.volumeIsRootFileSystem == false, mount.volumeIsInternal == false || removable else {
                throw FylSyncError("Only a locally mounted external drive can be synced in full. Choose a folder inside \(self.path).")
            }
            guard mount.volumeIsReadOnly == false else {
                throw FylSyncError("The drive at \(self.path) is read-only. Reconnect it with write access.")
            }
            guard let vol, UUID(uuidString: vol) != nil else {
                throw FylSyncError("FylSync can’t verify the identity of \(self.path). Choose a folder inside the drive.")
            }
        }
        identity = "disk:\(vol ?? String(device)):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
        if allowVolume { try checkRoot() }
    }
    func checkRoot() throws {
        let current = try Descriptor(open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY), path)
        guard try fileID(current.info()) == rootID else { throw FylSyncError("Folder changed or disconnected. Compare again.") }
    }
    private func checkItem(_ info: stat, _ name: String, on volume: dev_t? = nil) throws {
        guard info.st_dev == (volume ?? device), info.st_flags & UInt32(SF_DATALESS) == 0 else {
            throw FylSyncError(info.st_dev != (volume ?? device) ? "A different volume is mounted here."
                : "Cloud placeholder. Download a local copy first.", itemOnly: true)
        }
        if (info.st_mode & S_IFMT) == S_IFDIR { return }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            let kind = info.st_mode & S_IFMT
            let reason = kind == S_IFLNK ? "Symbolic link" : kind == S_IFREG ? "Hard-linked file" : "Special file"
            throw FylSyncError("\(reason) at \(finderPath(name)). Only ordinary files are supported.", itemOnly: true)
        }
        guard info.st_size >= 0 else { throw FylSyncError("Missing size for \(finderPath(name)).", itemOnly: true) }
    }
    private func openFile(_ directory: Descriptor, _ name: String) throws -> Descriptor {
        var s = stat()
        guard fstatat(directory.raw, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { throw posixFailure("Cannot inspect", name) }
        try checkItem(s, name)
        guard s.st_mode & S_IFMT == S_IFREG else { throw FylSyncError("A folder replaced \(finderPath(name)). Compare again.", itemOnly: true) }
        let f = try Descriptor(openat(directory.raw, name, O_NOFOLLOW | O_CLOEXEC | O_RDONLY | O_NONBLOCK), name)
        let inside = try f.info()
        try checkItem(inside, name)
        guard fileToken(inside) == fileToken(s) else { throw FylSyncError("Changed while opening \(finderPath(name)). Compare again.", itemOnly: true) }
        let forkSize = fgetxattr(f.raw,"com.apple.ResourceFork",nil,0,0,0)
        guard forkSize == 0 || (forkSize == -1 && (errno == ENOATTR || errno == ENOTSUP)) else {
            throw FylSyncError("Cannot safely copy the resource fork of \(finderPath(name)).", itemOnly: true)
        }
        return f
    }
    private func stamp(_ f: Descriptor, _ path: String, allowCancel: Bool = true,
                       on volume: dev_t? = nil, copyingTo output: Descriptor? = nil) throws -> Stamp {
        var buffer = [UInt8]()
        return try stamp(f, path, buffer: &buffer, allowCancel: allowCancel, on: volume, copyingTo: output)
    }

    private func stamp(_ f: Descriptor, _ path: String, buffer: inout [UInt8], allowCancel: Bool = true,
                       on volume: dev_t? = nil, copyingTo output: Descriptor? = nil,
                       stopped: () -> Bool = { false }, read: (Int) -> Void = { _ in }) throws -> Stamp {
        let s = try f.info()
        try checkItem(s, path, on: volume)
        var hash = SHA256(), offset: off_t = 0
        let capacity = min(1024 * 1024, max(1, Int(s.st_size)))
        if buffer.count < capacity { buffer = [UInt8](repeating: 0, count: capacity) }
        while offset < s.st_size {
            if allowCancel && (cancelled() || stopped()) { throw CancellationError() }
            let count = min(buffer.count, Int(s.st_size - offset))
            let n = pread(f.raw, &buffer, count, offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw posixFailure("Cannot finish reading", path) }
            try buffer.withUnsafeBytes {
                let bytes = UnsafeRawBufferPointer(rebasing: $0[..<n])
                hash.update(bufferPointer: bytes)
                try output?.appendBytes(bytes)
            }
            offset += Int64(n)
            read(n)
        }
        guard try fileToken(f.info()) == fileToken(s) else { throw FylSyncError("Changed while scanning \(finderPath(path)). Compare again.", itemOnly: true) }
        return Stamp(digest: hexDigest(hash.finalize()), size: s.st_size, token: fileToken(s))
    }
    func scan() throws -> [String:Stamp] { try scan(stopped: { false }) }

    func scan(stopped: () -> Bool, inventory: ScanInventory? = nil) throws -> [String:Stamp] {
        try checkRoot()
        let started = Int(Date().timeIntervalSince1970)
        var scratch = [UInt8]()
        var result = [String:Stamp]()
        func descend(_ directory: Descriptor, _ prefix: String, _ depth: Int) throws {
            guard depth < 128 else { throw FylSyncError("Folder nesting is too deep at \(prefix).") }
            let before = try directory.info()
            try checkItem(before, prefix)
            var seen = [String:String]()
            for component in try readNames(directory, prefix) {
                if cancelled() || stopped() { throw CancellationError() }
                if component.lowercased().hasPrefix(".fylsync-tmp-") {
                    throw FylSyncError("Unfinished transfer found at \(prefix + component). Recover the staged file and inspect the last run before syncing.")
                }
                if ignoreName(component) { continue }
                let name = prefix + component
                do {
                    var s = stat()
                    guard fstatat(directory.raw, component, &s, AT_SYMLINK_NOFOLLOW) == 0 else { throw posixFailure("Cannot inspect", name) }
                    let kind = s.st_mode & S_IFMT
                    let folder = kind == S_IFDIR
                    if excludes?(name, folder) == true {
                        if folder || excludes?(name, true) == true { continue }
                        if kind == S_IFREG { inventory?.filteredFile(name); continue }
                        // A link or special file may have replaced a folder
                        // containing matching files. Never infer a deletion.
                    }
                    try validatePath(name)
                    if let prior = seen.updateValue(name, forKey: foldName(component)) {
                        guard let inventory else { throw FylSyncError("Ambiguous names at \(name).") }
                        inventory.skip(prior, "Duplicate or case-colliding name in this folder.")
                        inventory.skip(name, "Duplicate or case-colliding name in this folder.")
                        continue
                    }
                    try checkItem(s, name)
                    inventory?.record(name, directory: folder)
                    if folder {
                        guard depth < 127 else { throw FylSyncError("Folder nesting exceeds the 128-level limit.", itemOnly: true) }
                        let next = try Descriptor(openat(directory.raw, component, dirFlags), name)
                        guard try fileID(next.info()) == fileID(s) else { throw FylSyncError("Folder changed during comparison.") }
                        try descend(next, name + "/", depth + 1)
                    } else {
                        let file = try openFile(directory, component)
                        if let inventory, let meter = inventory.meter {
                            let entry = DiskEntry(try file.info(), started: started)
                            meter.found(name, side: inventory.side, size: entry.size)
                            if component.lowercased() == "autorun.inf" {
                                inventory.inspected[name] = try inventory.inspectAutorun(name, size: entry.size, token: entry.token) {
                                    let handle = FileHandle(fileDescriptor: file.raw, closeOnDealloc: false)
                                    let data = try handle.read(upToCount: Int(entry.size)) ?? Data()
                                    guard try fileToken(file.info()) == entry.token else {
                                        throw FylSyncError("An autorun.inf file changed during inspection. Compare again.")
                                    }
                                    return data
                                }
                            } else {
                                inventory.entries[name] = entry
                                inventory.order.append(name)
                            }
                        } else if inventory?.metadataOnly != true {
                            result[name] = try stamp(file, name, buffer: &scratch, stopped: stopped)
                        }
                    }
                } catch let error as FylSyncError where error.itemOnly && inventory != nil {
                    inventory?.skip(name, error.message)
                }
            }
            guard try fileToken(directory.info()) == fileToken(before) else { throw FylSyncError("Folder changed during comparison. Compare again.") }
        }
        try descend(root, "", 0)
        try checkRoot()
        return result
    }
    // Reopen relative to the pinned root. Never associate a checksum with
    // metadata from an earlier file that occupied the same path.
    func checksum(_ path: String, entry: DiskEntry, buffer: inout [UInt8],
                  stopped: () -> Bool, read: (Int) -> Void) throws -> Stamp {
        let (dir, name) = try parent(path)
        let file = try openFile(dir, name)
        let value = try stamp(file, path, buffer: &buffer, stopped: stopped, read: read)
        guard value.token == entry.token else {
            throw FylSyncError("Changed while comparing \(finderPath(path)). Compare again.", itemOnly: true)
        }
        return value
    }

    private func parent(_ path: String, create: Bool = false) throws -> (Descriptor, String) {
        try checkRoot()
        try validatePath(path)
        var parts = path.components(separatedBy: "/")
        let last = parts.removeLast()
        var directory = root
        for p in parts {
            if create {
                if mkdirat(directory.raw, p, 0o700) == 0 {
                    guard fsync(directory.raw) == 0 else { throw posixFailure("Cannot flush parent of", p) }
                } else if errno != EEXIST { throw posixFailure("Cannot create", p) }
            }
            let child = try Descriptor(openat(directory.raw, p, dirFlags), p)
            try checkItem(child.info(), path)
            directory = child
        }
        return (directory, last)
    }
    // Recheck the opposite side during a long transfer. A file can
    // reappear after the last complete scan, invalidating a deletion.
    func requireAbsent(_ path: String) throws {
        try checkRoot()
        try validatePath(path)
        var directory = root
        let components = path.components(separatedBy: "/")
        for (index, component) in components.enumerated() {
            var item = stat()
            if fstatat(directory.raw, component, &item, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw posixFailure("Cannot check for a new file",path) }
                return
            }
            guard index != components.count - 1, item.st_mode & S_IFMT == S_IFDIR else {
                throw FylSyncError("The missing file reappeared or the parent changed at \(path). Stopped before deletion.")
            }
            let child = try Descriptor(openat(directory.raw,component,dirFlags),component)
            try checkItem(child.info(),path)
            directory = child
        }
        throw FylSyncError("Could not confirm that \(path) is missing.")
    }
    func requireCurrent(_ path: String, expected: Stamp) throws {
        let (dir, name) = try parent(path)
        let file = try openFile(dir,name)
        guard try fileToken(file.info()) == expected.token else {
            throw FylSyncError("Source changed after staging \(path). Stopped before writing.")
        }
    }
    private func checkpoint() throws {
        if cancelled() { throw CancellationError() }
    }
    private func compareBytes(_ first: Descriptor, _ second: Descriptor, _ path: String) throws {
        var callback = cancelled
        let result = withUnsafeMutablePointer(to: &callback) { pointer in
            fylsync_compare_fds_cancelable(first.raw, second.raw, pointer) { raw in
                guard let raw else { return 1 }
                return raw.assumingMemoryBound(to: Cancelled.self).pointee() ? 1 : 0
            }
        }
        if result == -2 { throw CancellationError() }
        guard result == 1 else { throw FylSyncError("Byte verification failed for \(path).") }
    }
    // Match the name to its pinned descriptor, including change and modification
    // times. Only clean up an uncommitted temporary file we still own.
    private func current(_ dir: Descriptor, _ name: String, _ token: String) -> Bool {
        var entry = stat()
        return fstatat(dir.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 &&
            entry.st_mode & S_IFMT == S_IFREG && entry.st_nlink == 1 && fileToken(entry) == token
    }
    private func discardTemporary(_ dir: Descriptor, _ name: String, _ temporary: Descriptor?) {
        guard let temporary, let info = try? temporary.info(), current(dir, name, fileToken(info)) else { return }
        _ = unlinkat(dir.raw, name, 0)
    }
    // Recovery lives beside the run journal and may be on a different volume.
    // Publish only a completed, checked file. A stopped copy stays outside
    // the final recovery path, including on media without clone support.
    func capture(_ path: String, expected: Stamp, stage: URL, cache: URL) throws {
        try checkpoint()
        let (dir, name) = try parent(path)
        let original = try openFile(dir, name)
        guard try fileToken(original.info()) == expected.token else {
            throw FylSyncError("Changed before saving the original of \(path).")
        }
        let storage = try Descriptor(open(stage.deletingLastPathComponent().path,
            O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY), "Recovery")
        let recoveryDevice = try storage.info().st_dev
        let temp = ".fylsync-tmp-" + UUID().uuidString
        var temporary: Descriptor?
        defer { discardTemporary(storage, temp, temporary) }
        let destination: Descriptor
        if recoveryDevice == device && fclonefileat(original.raw, storage.raw, temp, 0) == 0 {
            destination = try Descriptor(openat(storage.raw, temp, O_NOFOLLOW | O_CLOEXEC | O_RDONLY | O_NONBLOCK), temp)
            temporary = destination
        } else {
            destination = try Descriptor(openat(storage.raw, temp,
                 O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_RDWR, 0o600), temp)
            temporary = destination
            guard try stamp(original, path, copyingTo: destination) == expected else {
                throw FylSyncError("Original changed during recovery copy of \(path).")
            }
            try checkpoint()
            guard fcopyfile(original.raw, destination.raw, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                throw posixFailure("Cannot save original attributes for", path)
            }
        }
        try checkpoint()
        guard fsync(destination.raw) == 0 else { throw posixFailure("Cannot flush recovery copy of", path) }
        let saved = try stamp(destination, path, on: recoveryDevice)
        guard saved.size == expected.size, saved.digest == expected.digest else {
            throw FylSyncError("Original could not be verified in recovery for \(path).")
        }
        try compareBytes(original, destination, path)
        try requireCurrent(path, expected: expected)
        try checkpoint()
        guard current(storage, temp, saved.token) else { throw FylSyncError("Recovery copy changed for \(path).") }
        guard renameatx_np(storage.raw, temp, storage.raw, stage.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw posixFailure("Cannot publish recovery copy of", path)
        }
        temporary = nil
        guard fsync(storage.raw) == 0 else { throw posixFailure("Cannot flush recovery folder for", path) }
    }
    func compareToStage(_ path: String, expected: Stamp, stage: URL) throws {
        let (dir, name) = try parent(path)
        let original = try openFile(dir, name)
        let copy = try Descriptor(open(stage.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK), stage.path)
        guard try fileToken(original.info()) == expected.token else { throw FylSyncError("File changed at \(path).") }
        try compareBytes(original, copy, path)
        try requireCurrent(path, expected: expected)
    }
    @discardableResult
    func install(_ source: StagedFile, to path: String, expected: Stamp?, cache: URL,
                 recheck: () throws -> Void) throws -> Stamp {
        guard let result = try mutate(path, expected, source, recheck: recheck) else {
            throw FylSyncError("No verified file was installed at \(path).")
        }
        return result
    }
    func remove(_ path: String, expected: Stamp) throws {
        try remove(path, expected: expected, recheck: {})
    }
    func remove(_ path: String, expected: Stamp, recheck: () throws -> Void) throws {
        _ = try mutate(path, expected, nil, recheck: recheck)
    }

    // One same-volume metadata operation. The caller has already secured the
    // original and must separately revalidate the opposite endpoint. Never turn
    // a failed rename into a copy or a removal.
    @discardableResult
    func move(_ path: String, to newPath: String, expected: Stamp,
              recheck: () throws -> Void) throws -> Stamp {
        try checkpoint()
        try validatePath(path)
        try validatePath(newPath)
        guard foldName(path) != foldName(newPath) else {
            throw FylSyncError("The move has an ambiguous destination. Choose a distinct file name.")
        }
        let (oldDir, oldName) = try parent(path)
        let original = try openFile(oldDir, oldName)
        guard try stamp(original, path) == expected else { throw FylSyncError("Move source changed at \(path).") }
        try requireAbsent(newPath)
        let (newDir, newName) = try parent(newPath, create: true)
        try checkpoint()
        try recheck()
        try checkpoint()
        let (oldPin, _) = try parent(path)
        let (newPin, _) = try parent(newPath)
        guard try fileID(oldPin.info()) == fileID(oldDir.info()),
              try fileID(newPin.info()) == fileID(newDir.info()),
              current(oldDir, oldName, expected.token) else {
            throw FylSyncError("A file or parent changed before moving \(path).")
        }
        guard renameatx_np(oldDir.raw, oldName, newDir.raw, newName, UInt32(RENAME_EXCL)) == 0 else {
            throw posixFailure("Cannot move \(path) to", newPath)
        }
        // Finish checking the committed move even if cancellation arrives.
        // If an external writer intervenes, leave their bytes in place.
        do {
            guard fsync(newDir.raw) == 0, fsync(oldDir.raw) == 0 else { throw posixFailure("Cannot flush move to", newPath) }
            let moved = try openFile(newDir, newName)
            guard try fileID(moved.info()) == fileID(original.info()) else { throw FylSyncError("File identity changed.") }
            let result = try stamp(moved, newPath, allowCancel: false)
            guard result.digest == expected.digest, result.size == expected.size else { throw FylSyncError("Moved content changed.") }
            try requireAbsent(path)
            try requireCurrent(newPath, expected: result)
            return result
        } catch {
            throw FylSyncError("Move to \(newPath) may have completed. Review both paths and recovery copies. \(error.localizedDescription)")
        }
    }

    // Stream into an exclusive temporary inode. Chunk-level checks prevent a
    // long transfer from blocking cancellation or exhausting application memory.
    private func stream(_ source: StagedFile, to destination: Descriptor, path: String) throws -> Stamp {
        try source.check()
        let input = source.stamp
        guard input.size >= 0 else { throw FylSyncError("Invalid staged size for \(path).") }
        var offset: Int64 = 0
        while offset < input.size {
            try checkpoint()
            let count = Int(min(input.size - offset, 1024 * 1024))
            try autoreleasepool {
                let data = try source.chunk(at: offset, count: count)
                guard data.count == count else { throw FylSyncError("Short staged read for \(path).") }
                try data.withUnsafeBytes { try destination.appendBytes($0) }
            }
            offset += Int64(count)
            onChunk?(Int64(count))
        }
        try source.check()
        try checkpoint()
        guard fsync(destination.raw) == 0 else { throw posixFailure("Cannot flush temporary file for", path) }
        let verified = try stamp(destination, path)
        guard verified.size == input.size, verified.digest == input.digest else {
            throw FylSyncError("Disk staging verification failed for \(path).")
        }
        return verified
    }

    #if FYLSYNC_TESTS
    var afterSetAside: (() throws -> Void)?
    #endif

    // HFS+ supports exclusive rename but not RENAME_SWAP. Keep the original in
    // the same directory until both files have passed normal post-write checks.
    private func replaceWithoutSwap(in dir: Descriptor, name: String, path: String, previous: Descriptor,
                                    staged: String, token: String) throws -> String {
        let aside = ".fylsync-tmp-" + UUID().uuidString
        let exclusive = UInt32(RENAME_EXCL)
        guard renameatx_np(dir.raw, name, dir.raw, aside, exclusive) == 0 else {
            throw posixFailure("Cannot set aside", path)
        }
        do {
            #if FYLSYNC_TESTS
            try afterSetAside?()
            #endif
            guard fsync(dir.raw) == 0 else { throw posixFailure("Cannot flush folder for", path) }
            guard current(dir, aside, fileToken(try previous.info())), current(dir, staged, token) else {
                throw FylSyncError("A file changed while replacing \(path).")
            }
            guard renameatx_np(dir.raw, staged, dir.raw, name, exclusive) == 0 else {
                throw posixFailure("Cannot install", path)
            }
            return aside
        } catch {
            // Never overwrite a file created by another writer during the gap.
            guard let info = try? previous.info(), current(dir, aside, fileToken(info)),
                  renameatx_np(dir.raw, aside, dir.raw, name, exclusive) == 0 else {
                throw FylSyncError("Couldn’t replace \(path). Check \(aside) beside it and the recovery copies before continuing.")
            }
            _ = fsync(dir.raw)
            throw error
        }
    }

    // Recheck both sides after expensive I/O. Once rename succeeds, finish
    // verification before observing cancellation so no displaced file is lost.
    private func mutate(_ path: String, _ old: Stamp?, _ source: StagedFile?,
                        recheck: () throws -> Void) throws -> Stamp? {
        try checkpoint()
        let (dir, name) = try parent(path, create: old == nil)
        let temp = ".fylsync-tmp-" + UUID().uuidString
        var temporary: Descriptor?
        defer { discardTemporary(dir, temp, temporary) }
        var incoming: (descriptor: Descriptor, stamp: Stamp)?
        if let source {
            let f = try Descriptor(openat(dir.raw, temp, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600), temp)
            temporary = f
            incoming = (f, try stream(source, to: f, path: path))
        }
        var previous: Descriptor?
        if let old {
            let f = try openFile(dir, name)
            guard try stamp(f, path) == old else { throw FylSyncError("Target changed: \(path). Compare again.") }
            previous = f
        }
        try checkpoint()
        try recheck()
        try checkpoint()
        try source?.check()
        let (pin, _) = try parent(path)
        guard try fileID(pin.info()) == fileID(dir.info()) else { throw FylSyncError("Destination moved during sync.") }
        if let old, !current(dir, name, old.token) { throw FylSyncError("Target changed at \(path).") }
        if let incoming, !current(dir, temp, incoming.stamp.token) { throw FylSyncError("Temporary file changed at \(path).") }
        var displacedName = temp
        if incoming == nil {
            guard previous != nil, renameatx_np(dir.raw, name, dir.raw, temp, UInt32(RENAME_EXCL)) == 0 else {
                throw posixFailure("Cannot set aside", path)
            }
        } else if renameatx_np(dir.raw, temp, dir.raw, name, UInt32(previous == nil ? RENAME_EXCL : RENAME_SWAP)) != 0 {
            let failure = errno
            guard failure == ENOTSUP, let previous, let incoming else {
                throw posixFailure("Cannot install", path, failure)
            }
            displacedName = try replaceWithoutSwap(in: dir, name: name, path: path, previous: previous,
                                                   staged: temp, token: incoming.stamp.token)
        }
        temporary = nil
        var displacedToken: String?
        if let previous, let old {
            do {
                let displaced = try openFile(dir, displacedName)
                let verified = try stamp(displaced, path, allowCancel: false)
                guard try fileID(displaced.info()) == fileID(previous.info()),
                      verified.size == old.size, verified.digest == old.digest else {
                    throw FylSyncError("Unexpected displaced file.")
                }
                displacedToken = verified.token
            } catch {
                throw FylSyncError("Concurrent change at \(path). Stopped with displaced item preserved as \(displacedName) beside it. Review both files and recovery copies.")
            }
        }
        var result: Stamp?
        if let incoming {
            let installed = try openFile(dir, name)
            let actual = try stamp(installed, path, allowCancel: false)
            guard try fileID(installed.info()) == fileID(incoming.descriptor.info()),
                  actual.size == incoming.stamp.size, actual.digest == incoming.stamp.digest,
                  current(dir, name, actual.token) else {
                throw FylSyncError("Installed file verification failed at \(path). Check recovery copies and \(displacedName).")
            }
            result = actual
        }
        if let displacedToken {
            guard current(dir, displacedName, displacedToken) else {
                throw FylSyncError("Displaced file changed. Review \(displacedName) beside \(path) and the recovery copies.")
            }
            guard unlinkat(dir.raw, displacedName, 0) == 0 else { throw posixFailure("Cannot finish staging", displacedName) }
        }
        guard fsync(dir.raw) == 0 else { throw posixFailure("Cannot flush directory for", path) }
        return result
    }
}

extension Disk {
    // Look up only the requested directory. Preserve the case-collision rules
    // even on case-sensitive volumes, without hashing an entire working tree.
    func restoreDestination(for path: String) throws -> String {
        guard !BuiltInExclusions.containsMetadata(path) else {
            throw FylSyncError("A built-in exclusion protects this location. Use Show in Finder to retrieve the saved copy.")
        }
        try validatePath(path)
        try checkRoot()
        var directory = root
        let parts = path.components(separatedBy: "/")
        for name in parts.dropLast() {
            try checkpoint()
            let matches = try readNames(directory, path).filter { foldName($0) == foldName(name) }
            if matches.isEmpty { return path }
            guard matches == [name] else { throw FylSyncError("A folder has a conflicting spelling at \(name).") }
            let child = try Descriptor(openat(directory.raw, name, dirFlags), name)
            try checkItem(child.info(), path)
            directory = child
        }
        let occupied = Set(try readNames(directory, path).map(foldName))
        let leaf = parts.last!
        if !occupied.contains(foldName(leaf)) { return path }
        let stem = (leaf as NSString).deletingPathExtension
        let suffix = String(leaf.dropFirst(stem.count))
        let prefix = String(path.dropLast(leaf.count))
        for index in 1...(occupied.count + 1) {
            try checkpoint()
            let tag = index == 1 ? " (Restored)" : " (Restored \(index))"
            var base = stem
            while !base.isEmpty && (base + tag + suffix).utf16.count > 255 { base.removeLast() }
            let name = base + tag + suffix
            if !occupied.contains(foldName(name)) {
                try validatePath(prefix + name)
                return prefix + name
            }
        }
        throw FylSyncError("Could not find an unused filename for the restored copy.")
    }
}

// Only temporary files from this exact run may be unlinked. Pin the root and
// compare each staged identity after commit. Never recurse over unknown content.
final class TemporaryCopies {
    private let url: URL
    private let root: Descriptor
    private var expected = [String:String]()
    private let changed = FylSyncError("Temporary files changed. Inspect the recovery folder in Finder.")

    init(run: URL) throws {
        url = run
        root = try Descriptor(open(run.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY), run.path)
    }

    private func statEntry(_ key: String, directory: Bool = false) throws -> stat {
        var s = stat()
        guard fstatat(root.raw, key, &s, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              try s.st_dev == root.info().st_dev, s.st_uid == geteuid(),
              directory ? s.st_mode & S_IFMT == S_IFDIR : s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 else { throw changed }
        return s
    }

    func remember(_ files: [(String, Stamp)]) throws {
        for (key, stamp) in files {
            try validatePath(key)
            let entry = try statEntry(key)
            guard entry.st_size == stamp.size else { throw changed }
            expected[key] = fileToken(entry)
        }
    }

    func discard(removeRun: Bool, journal: Data, finished: Int) throws {
        let parent = try Descriptor(open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY), url.path)
        func checkRoot() throws {
            var current = stat()
            guard fstatat(parent.raw, url.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  try fileID(current) == fileID(root.info()) else { throw changed }
        }
        try checkRoot()
        if removeRun {
            var controls = ["Review.json": journal]
            if finished >= 100 { controls["LastCheckpoint.txt"] = Data(String(finished / 100 * 100).utf8) }
            for (name, data) in controls {
                let s = try statEntry(name)
                guard s.st_size == data.count, try Data(contentsOf: url.appendingPathComponent(name)) == data else { throw changed }
                expected[name] = fileToken(s)
            }
        }
        var folders = [String:String]()
        for (key, token) in expected {
            guard try fileToken(statEntry(key)) == token else { throw changed }
            var prefix = (key as NSString).deletingLastPathComponent
            while !prefix.isEmpty && folders[prefix] == nil {
                folders[prefix] = try fileID(statEntry(prefix, directory: true))
                prefix = (prefix as NSString).deletingLastPathComponent
            }
        }
        func remove(_ key: String, directory: Bool, token: String) throws {
            let name = (key as NSString).lastPathComponent
            let path = (key as NSString).deletingLastPathComponent
            let dir = try path.isEmpty ? root : Descriptor(openat(root.raw, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY), path)
            if !path.isEmpty, try fileID(dir.info()) != folders[path] { throw changed }
            var live = stat()
            guard fstatat(dir.raw, name, &live, AT_SYMLINK_NOFOLLOW) == 0,
                  (directory ? fileID(live) : fileToken(live)) == token else { throw changed }
            if unlinkat(dir.raw, name, directory ? AT_REMOVEDIR : 0) != 0 {
                if directory && !removeRun && errno == ENOTEMPTY { return }
                throw posixFailure("Cannot remove temporary copy", key)
            }
        }
        for (key, token) in expected where key.contains("/") { try remove(key, directory: false, token: token) }
        for key in folders.keys.sorted(by: { $0.count > $1.count }) {
            try remove(key, directory: true, token: folders[key]!)
        }
        if removeRun {
            try checkRoot()
            for (key, token) in expected where !key.contains("/") { try remove(key, directory: false, token: token) }
            guard unlinkat(parent.raw, url.lastPathComponent, AT_REMOVEDIR) == 0 else { throw changed }
        }
    }
}
