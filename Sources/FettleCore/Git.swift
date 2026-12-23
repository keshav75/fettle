import Foundation

/// Compares names the way a Mac's disk does, or more loosely. `ſ` counts as `s` and `ß` as `ss`,
/// so an oddly spelled name can't slip past a list.
func folded(_ name: String) -> String {
    if name.utf8.allSatisfy({ $0 < 128 }) { return name.lowercased() }
    return name.folding(options: .caseInsensitive, locale: nil).decomposedStringWithCompatibilityMapping
        .lowercased().replacingOccurrences(of: "ß", with: "ss")
}

/// Reads what it needs from a repository's files. It never runs git, because a repository's
/// settings can make git run other programs.
///
/// Whenever it can't be sure, the answer is the one that leaves things alone.
struct Git {
    private var indexes: [String: Index?] = [:]

    /// Whether anything in this folder may be saved in a repository, looking at every one it could be part of.
    mutating func mayTrack(_ path: String, home: String) -> Bool {
        for root in Self.repositories(above: path, home: home) {
            if indexes[root] == nil { indexes[root] = .some(Self.folder(root).flatMap(Index.init)) }
            guard case let index?? = indexes[root], !index.holds(String(path.dropFirst(root.count + 1))) else { return true }
        }
        return false
    }

    /// Every folder above this one that has a `.git`, innermost first, up to and including home.
    static func repositories(above path: String, home: String) -> [String] {
        var found: [String] = []
        var folder = (path as NSString).deletingLastPathComponent
        while folder == home || folder.hasPrefix(home + "/") {
            if ProjectScanner.exists(folder + "/.git") { found.append(folder) }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return found
    }

    /// Commits, pulls, and an editor that has the project open all change these.
    static func lastUsed(_ root: String) -> Date {
        guard let folder = folder(root) else { return .distantFuture }
        return ["HEAD", "index", "logs/HEAD", "FETCH_HEAD"].map { ProjectScanner.date(folder + "/" + $0) }.max()!
    }

    /// Usually `.git`, but in a worktree or submodule that's a small file saying where the real one is.
    /// Nil if the real one is missing.
    private static func folder(_ root: String) -> String? {
        let path = root + "/.git"
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var folder = path
        if info.st_mode & S_IFMT != S_IFDIR {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8), text.hasPrefix("gitdir: ") else { return nil }
            let target = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
            folder = target.hasPrefix("/") ? target : root + "/" + target
        }
        return ProjectScanner.exists(folder + "/HEAD") ? folder : nil
    }

    /// Git's list of the files it has saved: https://git-scm.com/docs/index-format
    struct Index {
        private var paths: [String] = []

        /// Nil if any part of it can't be understood.
        init?(_ folder: String) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: folder + "/index")) else { return nil }
            let bytes = [UInt8](data)
            // Newer repositories use longer checksums. Only the right length makes everything line up.
            guard let paths = Self.read(bytes, checksum: 20) ?? Self.read(bytes, checksum: 32) else { return nil }
            self.paths = paths
        }

        func holds(_ path: String) -> Bool {
            let path = folded(path), inside = path + "/"
            // A saved name ending in "/" stands for everything below it, in repositories that are partly checked out.
            return paths.contains { $0 == path || $0.hasPrefix(inside) || $0.hasSuffix("/") && inside.hasPrefix($0) }
        }

        private static func read(_ bytes: [UInt8], checksum: Int) -> [String]? {
            func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
            let end = bytes.count - checksum
            guard end >= 12, bytes.starts(with: "DIRC".utf8), case let version = number(4), (2...4).contains(version) else { return nil }

            var paths: [String] = [], name: [UInt8] = [], at = 12
            for _ in 0..<number(8) {
                let start = at
                at += 40 + checksum
                guard at + 2 < end else { return nil }
                let isExtended = bytes[at] & 0x40 != 0
                at += isExtended ? 4 : 2
                if version == 4 {
                    // Each name says how much of the end of the previous one to drop, then adds its own ending.
                    var drop = -1, more = true
                    while more {
                        guard at < end, drop < bytes.count else { return nil }
                        drop = (drop + 1) << 7 | Int(bytes[at] & 0x7F)
                        more = bytes[at] & 0x80 != 0
                        at += 1
                    }
                    guard drop <= name.count else { return nil }
                    name.removeLast(drop)
                } else {
                    name.removeAll(keepingCapacity: true)
                }
                guard at < end, let stop = bytes[at..<end].firstIndex(of: 0) else { return nil }
                name += bytes[at..<stop]
                paths.append(folded(String(decoding: name, as: UTF8.self)))
                at = version == 4 ? stop + 1 : start + (stop - start + 8) / 8 * 8
            }
            // After the names come optional sections. A lowercase one changes what the names mean.
            while at + 8 <= end {
                let kind = String(decoding: bytes[at..<at + 4], as: UTF8.self)
                if kind.first?.isLowercase == true, kind != "sdir" { return nil }
                at += 8 + number(at + 4)
            }
            return at == end ? paths : nil
        }
    }
}
