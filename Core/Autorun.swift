// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Read only the configuration. Never resolve command targets or load icons.
enum Autorun {
    static let limit = 64 * 1024

    static func warning(in bytes: Data) -> String? {
        let unknown = "FylSync couldn’t inspect this autorun.inf as text. Check it before using the drive on Windows."
        let text: String
        if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
            guard bytes.count.isMultiple(of: 2), let decoded = String(data: bytes, encoding: .utf16) else { return unknown }
            text = decoded
        } else {
            // Directive names are ASCII even in legacy Windows code pages.
            text = String(decoding: bytes, as: UTF8.self)
        }
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{feff}"))
        var unreadable = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: trim)
            if line.utf8.contains(where: { $0 < 32 && $0 != 9 }) { unreadable = true }
            guard !line.hasPrefix(";"), !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: separator)...].trimmingCharacters(in: trim)
            guard !value.isEmpty else { continue }
            let key = line[..<separator].trimmingCharacters(in: trim).lowercased()
            if key == "open" || key == "shellexecute" || (key.hasPrefix("shell\\") && key.hasSuffix("\\command")) {
                return "This file contains a Windows launch command. Don’t open the referenced program."
            }
        }
        return unreadable ? unknown : nil
    }
}

extension ScanInventory {
    // Reinspect even with equal timestamps, cached hashes or a server digest.
    // Compatibility Scan never reads media.
    func inspectAutorun(_ path: String, size: Int64, token: String, digest: String? = nil,
                        load: () throws -> Data) throws -> Stamp? {
        precondition(!metadataOnly)
        guard size <= Autorun.limit else {
            skip(path, "This autorun.inf exceeds the 64 KiB inspection limit. Check it before using the drive on Windows.",
                 autorunWarning: true)
            return nil
        }
        meter?.prepare(files: 1, bytes: size, cached: 0, matched: 0)
        meter?.begin(path, side: side)
        defer { meter?.checked() }
        let bytes = try load()
        let hash = sha256(bytes)
        guard bytes.count == size, digest == nil || digest?.lowercased() == hash else {
            throw FylSyncError("An autorun.inf file changed during inspection. Compare again.")
        }
        meter?.add(bytes.count)
        if let reason = Autorun.warning(in: bytes) {
            skip(path, reason, autorunWarning: true)
            return nil
        }
        return Stamp(digest: hash, size: size, token: token)
    }
}
