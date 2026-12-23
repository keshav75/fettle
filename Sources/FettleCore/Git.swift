import CryptoKit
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
    /// Folders whose files belong to a repository that isn't directly in them.
    private var covered: [String] = []

    /// Folders that version control tools keep their records in. Fettle can only read git's.
    static let repositoryNames: Set<String> = [".git", ".hg", ".jj", ".svn", ".bzr", ".pijul", "_darcs"]

    /// Remembers a repository whose settings say its files are somewhere else.
    mutating func note(_ root: String) {
        if let place = Self.filesElsewhere(root) { covered.append(place) }
    }

    func isCoveredFromElsewhere(_ path: String) -> Bool { covered.contains { path.utf8.starts(with: ($0 + "/").utf8) } }

    /// Whether anything in this folder may be saved in a repository, looking at every one it could be part of.
    mutating func mayTrack(_ path: String, home: String) -> Bool {
        for folder in Self.folders(above: path, home: home) {
            if Self.repositoryNames.contains(where: { $0 != ".git" && ProjectScanner.exists(folder + "/" + $0) }) { return true }
        }
        for root in Self.repositories(above: path, home: home) {
            if Self.filesElsewhere(root) != nil { return true }
            if indexes[root] == nil { indexes[root] = .some(Self.folder(root).flatMap(Index.init)) }
            let relative = String(decoding: path.utf8.dropFirst(root.utf8.count + 1), as: UTF8.self)
            guard case let index?? = indexes[root], !index.holds(relative) else { return true }
            // A submodule keeps its own list. If that's missing, there's no telling what's saved in it.
            var above = (relative as NSString).deletingLastPathComponent
            while !above.isEmpty {
                if index.links.contains(folded(above)), !ProjectScanner.exists(root + "/" + above + "/.git") { return true }
                above = (above as NSString).deletingLastPathComponent
            }
        }
        return false
    }

    /// Every folder above this one that has a `.git`, innermost first, up to and including home.
    static func repositories(above path: String, home: String) -> [String] {
        folders(above: path, home: home).filter { ProjectScanner.exists($0 + "/.git") }
    }

    private static func folders(above path: String, home: String) -> [String] {
        var found: [String] = []
        var folder = (path as NSString).deletingLastPathComponent
        while folder == home || folder.utf8.starts(with: (home + "/").utf8) {
            found.append(folder)
            folder = (folder as NSString).deletingLastPathComponent
        }
        return found
    }

    /// Where the repository's files are, if its settings say that isn't the folder it's in.
    private static func filesElsewhere(_ root: String) -> String? {
        guard let folder = folder(root) else { return nil }
        for file in ["/config", "/config.worktree"] {
            guard let text = try? String(contentsOfFile: folder + file, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let setting = (line.split(separator: "]").last ?? "").split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard setting.count == 2, setting[0].lowercased() == "worktree" else { continue }
                let value = setting[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let place = (value.hasPrefix("/") ? value : folder + "/" + value)
                let real = realpath(place, nil).map { pointer in
                    defer { free(pointer) }
                    return String(cString: pointer)
                } ?? (place as NSString).standardizingPath
                return real == root ? nil : real
            }
        }
        return nil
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
        /// Submodules: folders that are repositories of their own.
        private(set) var links: Set<String> = []

        /// Nil if any part of it can't be understood.
        init?(_ folder: String) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: folder + "/index")) else { return nil }
            let bytes = [UInt8](data)
            // Newer repositories use longer checksums. Only the right length makes everything line up.
            for length in [20, 32] where bytes.count > length {
                // Git can be told to skip the checksum, and then writes zeros.
                let content = bytes.dropLast(length), sum = bytes.suffix(length)
                let isWhole = sum.allSatisfy { $0 == 0 } || (length == 20 ? sum.elementsEqual(Insecure.SHA1.hash(data: content)) : sum.elementsEqual(SHA256.hash(data: content)))
                if isWhole, let list = Self.read(bytes, checksum: length) {
                    (paths, links) = list
                    return
                }
            }
            return nil
        }

        func holds(_ path: String) -> Bool {
            // Compared byte by byte, because "/" and an accent after it would count as one letter.
            let path = folded(path).utf8, inside = Array(path) + [UInt8(ascii: "/")]
            // A saved name ending in "/" stands for everything below it, in repositories that are partly checked out.
            return paths.contains { $0.utf8.elementsEqual(path) || $0.utf8.starts(with: inside) || $0.utf8.last == inside.last && inside.starts(with: $0.utf8) }
        }

        private static func read(_ bytes: [UInt8], checksum: Int) -> (paths: [String], links: Set<String>)? {
            func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
            let end = bytes.count - checksum
            guard end >= 12, bytes.starts(with: "DIRC".utf8), case let version = number(4), (2...4).contains(version) else { return nil }

            var paths: [String] = [], links: Set<String> = [], name: [UInt8] = [], at = 12, total = 0
            for _ in 0..<number(8) {
                let start = at
                at += 40 + checksum
                guard at + 2 < end else { return nil }
                let isLink = bytes[start + 26] & 0xF0 == 0xE0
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
                total += name.count
                // Longer than any real path, or more than any real list. Someone made this to cause trouble.
                guard name.count <= Int(PATH_MAX), total < 300_000_000 else { return nil }
                paths.append(folded(String(decoding: name, as: UTF8.self)))
                if isLink { links.insert(paths.last!) }
                at = version == 4 ? stop + 1 : start + (stop - start + 8) / 8 * 8
            }
            // After the names come optional sections. A lowercase one changes what the names mean.
            while at + 8 <= end {
                let kind = String(decoding: bytes[at..<at + 4], as: UTF8.self)
                if kind.first?.isLowercase == true, kind != "sdir" { return nil }
                at += 8 + number(at + 4)
            }
            return at == end ? (paths, links) : nil
        }
    }
}
