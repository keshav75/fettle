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
    /// Repositories whose files aren't next to them, or whose own folder isn't called `.git`.
    private var elsewhere: [(place: String, folder: String)] = []

    /// What version control tools keep their records in. Fettle can only read git's.
    static let repositoryNames: Set<String> = [".git", ".hg", ".jj", ".sl", ".svn", ".bzr", ".pijul", "_darcs", ".fslckout", "_FOSSIL_", "CVS"]
    private static let otherRecords = repositoryNames.subtracting([".git", "CVS"]) + ["CVS/Entries"] // "cvs" alone can be someone's CVs.

    /// Remembers where the files of the repository in this folder are, if that's somewhere else.
    mutating func note(_ root: String) {
        guard let folder = Self.folder(root) else { return }
        for place in Self.places(folder) where place != root { elsewhere.append((place, folder)) }
    }

    /// Remembers a repository whose own folder has another name. Its files are next to it, unless its settings say otherwise.
    mutating func note(folder: String) {
        let places = Self.places(folder)
        for place in places { elsewhere.append((place, folder)) }
        if places.isEmpty, ProjectScanner.exists(folder + "/index") { elsewhere.append(((folder as NSString).deletingLastPathComponent, folder)) }
    }

    /// Whether anything in this folder may be saved in one of those. Only right once everything has been searched.
    mutating func isTrackedFromElsewhere(_ path: String) -> Bool {
        let inside = folded(path) + "/"
        return elsewhere.contains { place, folder in
            let around = folded(place) + "/"
            if around.utf8.starts(with: inside.utf8) { return true }
            guard inside.utf8.starts(with: around.utf8) else { return false }
            return index(folder)?.holds(String(decoding: path.utf8.dropFirst(place.utf8.count + 1), as: UTF8.self)) ?? true
        }
    }

    /// Whether anything in this folder may be saved in a repository, looking at every one it could be part of.
    mutating func mayTrack(_ path: String, home: String) -> Bool {
        for folder in Self.folders(above: path, home: home) where Self.otherRecords.contains(where: { ProjectScanner.exists(folder + "/" + $0) }) {
            return true
        }
        for root in Self.repositories(above: path, home: home) {
            guard let folder = Self.folder(root), !Self.places(folder).contains(where: { $0 != root }) else { return true }
            // Has no files of its own. Its worktrees do, and each keeps its own list.
            if Self.settings("bare", in: folder) == ["true"], !ProjectScanner.exists(folder + "/index") { continue }
            let relative = String(decoding: path.utf8.dropFirst(root.utf8.count + 1), as: UTF8.self)
            guard let index = index(folder), !index.holds(relative) else { return true }
            // A submodule keeps its own list. If that's missing, there's no telling what's saved in it.
            var above = (relative as NSString).deletingLastPathComponent
            while !above.isEmpty {
                if index.links.contains(folded(above)), !ProjectScanner.exists(root + "/" + above + "/.git") { return true }
                above = (above as NSString).deletingLastPathComponent
            }
        }
        return false
    }

    private mutating func index(_ folder: String) -> Index? {
        if let known = indexes[folder] { return known }
        let index = Index(folder)
        indexes.updateValue(index, forKey: folder)
        return index
    }

    /// Whether this is a repository's own folder, whatever it's called.
    static func isFolder(_ path: String) -> Bool { ["HEAD", "objects", "refs"].allSatisfy { ProjectScanner.exists(path + "/" + $0) } }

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

    /// Where a repository's files are, if its settings say so.
    private static func places(_ folder: String) -> [String] {
        settings("worktree", in: folder).map { value in
            let place = value.hasPrefix("/") ? value : folder + "/" + value
            guard let real = realpath(place, nil) else { return (place as NSString).standardizingPath }
            defer { free(real) }
            return String(cString: real)
        }
    }

    /// Every value of a setting in a repository's own settings: https://git-scm.com/docs/git-config#_syntax
    private static func settings(_ name: String, in folder: String) -> [String] {
        ["/config", "/config.worktree"].flatMap { file -> [String] in
            let text = String(decoding: FileManager.default.contents(atPath: folder + file) ?? Data(), as: UTF8.self)
            return text.replacingOccurrences(of: "\\\r\n", with: "").replacingOccurrences(of: "\\\n", with: "").split(whereSeparator: \.isNewline).compactMap { line in
                var line = line.drop(while: \.isWhitespace)
                // A setting can follow its section's name on the same line.
                if line.first == "[" { line = plain(line, until: "]").rest }
                let (key, value) = plain(line, until: "=")
                guard key.trimmingCharacters(in: .whitespaces).lowercased() == name else { return nil }
                return plain(value, until: nil).text.trimmingCharacters(in: .whitespaces)
            }
        }
    }

    /// Reads up to a character, or to the end or a comment, without quotes and escapes. `rest` is what comes after.
    private static func plain(_ line: Substring, until end: Character?) -> (text: String, rest: Substring) {
        var text = "", isQuoted = false, isEscaped = false
        for index in line.indices {
            let letter = line[index]
            if isEscaped {
                text.append(letter == "t" ? "\t" : letter == "n" ? "\n" : letter)
                isEscaped = false
            } else if letter == "\\" {
                isEscaped = true
            } else if letter == "\"" {
                isQuoted.toggle()
            } else if !isQuoted, letter == end {
                return (text, line[line.index(after: index)...])
            } else if !isQuoted, letter == ";" || letter == "#" {
                return (text, "")
            } else {
                text.append(letter)
            }
        }
        return (text, "")
    }

    /// Commits, pulls, and an editor that has the project open all change these.
    static func lastUsed(_ root: String) -> Date { folder(root).map(lastUsed(in:)) ?? .distantFuture }

    static func lastUsed(in folder: String) -> Date {
        ["HEAD", "index", "logs/HEAD", "FETCH_HEAD"].map { ProjectScanner.date(folder + "/" + $0) }.max()!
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
