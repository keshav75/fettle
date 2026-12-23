import Foundation

public struct Measurement: Sendable, Equatable {
    /// Space that removing this would give back.
    public var bytes: Int64 = 0
    /// Space also used by copies elsewhere, which removing this would not give back.
    public var sharedBytes: Int64 = 0
    public var files = 0
    public var unreadable = 0
    /// When any file in here last changed or arrived.
    public var newest = Date.distantPast
    /// There's a repository somewhere inside, from git or another version control tool.
    public var holdsRepository = false
}

public enum Sizer {
    /// Adds up the space used by a file or folder. Never follows links or leaves the volume.
    /// Returns nil if cancelled.
    ///
    /// Two kinds of files share space on a Mac: hard links (one file with several names) and clones
    /// (copies that share storage until one changes). Both only count when every copy is in here.
    public static func measure(_ path: String, isCancelled: () -> Bool = { false }) -> Measurement? {
        var result = Measurement()
        guard let root = strdup(path) else { return result }
        defer { free(root) }
        var roots: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let tree = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return result }
        defer { fts_close(tree) }

        struct Shared { var seen = 0, copies = 0, bytes: Int64 = 0 }
        var links: [UInt64: Shared] = [:]
        var clones: [UInt64: Shared] = [:]
        var visited = 0
        var newest = 0
        while let entry = fts_read(tree) {
            visited += 1
            if visited % 512 == 0, isCancelled() { return nil }
            if !result.holdsRepository, entry.pointee.fts_level > 0, isRepository(entry.pointee) { result.holdsRepository = true }
            switch Int32(entry.pointee.fts_info) {
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard let info = entry.pointee.fts_statp?.pointee else { continue }
                let bytes = Int64(info.st_blocks) * 512
                result.files += 1
                newest = max(newest, info.st_mtimespec.tv_sec, info.st_birthtimespec.tv_sec)
                let clone = bytes > 0 ? cloneInfo(entry.pointee.fts_accpath) : nil
                let own = min(clone?.own ?? bytes, bytes)
                if info.st_nlink > 1 {
                    // Counted once, however many of its names are in here.
                    if links[info.st_ino] == nil { result.sharedBytes += bytes - own }
                    links[info.st_ino, default: Shared(copies: Int(info.st_nlink), bytes: own)].seen += 1
                    continue
                }
                result.bytes += own
                if let clone, clone.copies > 1 {
                    var shared = clones[clone.id] ?? Shared(copies: clone.copies)
                    shared.seen += 1
                    shared.bytes = max(shared.bytes, bytes - own)
                    clones[clone.id] = shared
                } else {
                    // Shares space with a copy that has since been edited. There's no telling where that copy is.
                    result.sharedBytes += bytes - own
                }
            case FTS_DNR, FTS_ERR, FTS_NS:
                result.unreadable += 1
            default:
                break
            }
        }
        if newest > 0 { result.newest = Date(timeIntervalSince1970: TimeInterval(newest)) }
        for shared in Array(links.values) + Array(clones.values) {
            if shared.seen >= shared.copies { result.bytes += shared.bytes } else { result.sharedBytes += shared.bytes }
        }
        return result
    }

    private static func isRepository(_ entry: FTSENT) -> Bool {
        let length = Int(entry.fts_namelen), name = entry.fts_path + Int(entry.fts_pathlen) - length
        if length <= 9, [UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "C")].contains(UInt8(bitPattern: name[0])), Git.repositoryNames.contains(String(cString: name)) {
            return length != 3 || name[0] != UInt8(ascii: "C") || ProjectScanner.exists(String(cString: entry.fts_path) + "/Entries")
        }
        // A repository without a folder for its files has git's own parts lying open.
        guard length == 7, memcmp(name, "objects", 7) == 0, entry.fts_info == FTS_D else { return false }
        return Git.isFolder(String(String(cString: entry.fts_path).dropLast(length + 1)))
    }

    /// How much of a clone is its own, and how many untouched copies share the rest. Nil for ordinary files.
    private static func cloneInfo(_ path: UnsafePointer<CChar>) -> (own: Int64, id: UInt64, copies: Int)? {
        let sharing = attrgroup_t(ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS | ATTR_CMNEXT_CLONE_REFCNT)
        guard let clone = ask(path, sharing, { (id: $0.loadUnaligned(as: UInt64.self),
                                               flags: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self),
                                               copies: $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self)) }),
              clone.copies > 1 || clone.flags & UInt64(EF_MAY_SHARE_BLOCKS) != 0,
              // Slow for files in many pieces, so it's only asked when it matters.
              let own = ask(path, attrgroup_t(ATTR_CMNEXT_PRIVATESIZE), { $0.loadUnaligned(as: Int64.self) })
        else { return nil }
        return (own, clone.id, Int(clone.copies))
    }

    private static func ask<Answer>(_ path: UnsafePointer<CChar>, _ attributes: attrgroup_t,
                                    _ read: (UnsafeRawPointer) -> Answer) -> Answer? {
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        wanted.forkattr = attributes
        return withUnsafeTemporaryAllocation(byteCount: 64, alignment: 8) { buffer in
            // The reply is a 4-byte length, 20 bytes saying which answers were given, then the answers in order.
            guard getattrlist(path, &wanted, buffer.baseAddress!, buffer.count,
                              UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0,
                  buffer.loadUnaligned(fromByteOffset: 20, as: attrgroup_t.self) == attributes else { return nil }
            return read(UnsafeRawPointer(buffer.baseAddress!) + 24)
        }
    }
}
