import Foundation

public protocol TrashCan: Sendable {
    /// The folder trashed items end up in.
    var folder: String { get }
    /// Moves an item to the Trash and returns where it went.
    func trash(_ path: String) throws -> String
}

public struct SystemTrash: TrashCan {
    public let folder: String
    public init(home: URL) { folder = PathGuard(home: home).home + "/.Trash" }

    public func trash(_ path: String) throws -> String {
        var result: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        guard let moved = result?.path else { throw CocoaError(.fileWriteUnknown) }
        return moved
    }
}

public struct Problem: Sendable, Identifiable, Hashable {
    public let id = UUID()
    public let name: String
    public let reason: String
    public init(name: String, reason: String) {
        self.name = name
        self.reason = reason
    }
}

/// What happened, in a form the app can show.
public struct Report: Sendable {
    public var cleanup: Cleanup?
    public var problems: [Problem] = []
    /// Things that went fine but are worth knowing.
    public var notes: [String] = []
}

/// The only part of Fettle that changes files.
///
/// Every change is written to the history before it happens. If the history can't be saved, nothing moves.
public actor Cleaner {
    private let pathGuard: PathGuard
    private let trashCan: any TrashCan
    private let store: HistoryStore
    private var lock: HistoryStore.Lock?
    private var cleanups: [Cleanup] = []

    public init(home: URL, trashCan: any TrashCan, historyFile: URL) {
        pathGuard = PathGuard(home: home)
        self.trashCan = trashCan
        store = HistoryStore(file: historyFile)
    }

    /// Newest first. Also notices items that have left the Trash since last time.
    public func history() -> [Cleanup] {
        guard prepare() == nil else { return (try? store.load()) ?? [] }
        let before = cleanups
        for (row, cleanup) in cleanups.enumerated() {
            for (column, item) in cleanup.items.enumerated() where item.state == .inTrash || item.state == .deleting {
                if case .gone = presence(of: item) {
                    cleanups[row].items[column].state = item.state == .deleting ? .deleted : .gone
                }
            }
        }
        if cleanups != before { try? store.save(cleanups) }
        return cleanups
    }

    /// Takes the lock and loads the history the first time it's needed. Returns a reason not to go on.
    private func prepare() -> Problem? {
        guard lock == nil else { return nil }
        do {
            guard let newLock = try store.lock() else {
                return Problem(name: "Fettle is open twice", reason: "Quit the other copy, then try again.")
            }
            cleanups = try store.load()
            lock = newLock
            finishInterruptedMoves()
            return nil
        } catch {
            return Problem(name: "Nothing was changed",
                           reason: "Fettle can't use its undo history: \(error.localizedDescription)")
        }
    }

    // MARK: Move to Trash

    public func moveToTrash(_ findings: [Finding], use: [Finding.ID: Use] = [:]) -> Report {
        var report = Report()
        if let problem = prepare() { return Report(problems: [problem]) }
        cleanups.insert(Cleanup(), at: 0)

        moving: for finding in findings {
            let use = use[finding.id] ?? Use()
            if !use.blockedBy.isEmpty {
                report.problems.append(Problem(name: finding.name, reason: Self.inUse(use.blockedBy)))
                continue
            }
            for part in finding.parts {
                if let programs = use.busyPaths[part.path] {
                    report.problems.append(Problem(name: finding.name, reason: Self.inUse(programs)))
                    continue
                }
                do {
                    try pathGuard.check(part.path)
                    try moveRecorded(part.path, bytes: part.bytes, findingID: finding.id, name: finding.name, in: 0)
                } catch let stop as Stop {
                    report.problems.append(Problem(name: finding.name, reason: stop.reason))
                    break moving
                } catch {
                    report.problems.append(Problem(name: finding.name, reason: Self.explain(error)))
                }
            }
        }
        if cleanups[0].items.isEmpty {
            cleanups.removeFirst()
            try? store.save(cleanups)
        } else {
            report.cleanup = cleanups[0]
        }
        return report
    }

    /// The history can't be saved any more, so carrying on would mean moves that can't be undone.
    private struct Stop: Error { let reason: String }

    /// Writes down the move, makes it, then writes down where it went.
    private func moveRecorded(_ path: String, bytes: Int64, findingID: String, name: String, in row: Int) throws {
        let identity = try Identity(path)
        let item = TrashedItem(findingID: findingID, name: name, originalPath: path, bytes: bytes,
                               inode: identity.inode, created: identity.created, state: .moving)
        cleanups[row].items.append(item)
        let column = cleanups[row].items.count - 1
        do {
            try store.save(cleanups)
        } catch {
            cleanups[row].items.remove(at: column)
            throw Stop(reason: "Fettle stopped because it couldn't save its undo history. \(error.localizedDescription)")
        }

        let trashPath: String
        do {
            trashPath = try trashCan.trash(path)
        } catch {
            cleanups[row].items.remove(at: column)
            try? store.save(cleanups)
            throw error
        }
        cleanups[row].items[column].trashPath = trashPath
        cleanups[row].items[column].state = .inTrash
        do {
            try store.save(cleanups)
        } catch {
            // Undo this move now, because it might not be possible later.
            if (try? FileManager.default.moveItem(atPath: trashPath, toPath: path)) != nil {
                cleanups[row].items.remove(at: column)
            }
            throw Stop(reason: "Fettle stopped because it couldn't save its undo history. \(error.localizedDescription)")
        }
    }

    /// Sorts out moves that were cut short by a crash or a power cut.
    private func finishInterruptedMoves() {
        var changed = false
        for row in cleanups.indices {
            cleanups[row].items = cleanups[row].items.compactMap { item in
                guard item.state == .moving else { return item }
                changed = true
                if item.matches(try? Identity(item.originalPath)) { return nil } // It never moved.
                var item = item
                let likely = trashCan.folder + "/" + (item.originalPath as NSString).lastPathComponent
                let path = item.matches(try? Identity(likely)) ? likely : Identity.path(of: item.inode, near: pathGuard.home)
                item.trashPath = path ?? ""
                item.state = .inTrash
                if case .gone = presence(of: item) { item.state = .gone }
                return item
            }
        }
        cleanups.removeAll { $0.items.isEmpty }
        if changed { try? store.save(cleanups) }
    }

    // MARK: Put back

    public func putBack(cleanup id: Cleanup.ID, item only: TrashedItem.ID? = nil,
                        use: [Finding.ID: Use] = [:]) -> Report {
        change(id, only, where: { $0 == .inTrash }) { row, column, report in
            let item = cleanups[row].items[column]
            switch presence(of: item) {
            case .gone:
                cleanups[row].items[column].state = .gone
                return "It's no longer in the Trash, so it can't be put back."
            case .unknown(let error): return Self.explain(error)
            case .there: break
            }
            do {
                try pathGuard.checkPlace(item.originalPath)
                let parent = (item.originalPath as NSString).deletingLastPathComponent
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)

                // The app may have started a new cache since. The one being put back wins, and the newer
                // one is moved to the Trash like anything else, so it can be put back too.
                if (try? Identity(item.originalPath)) != nil {
                    let use = use[item.findingID] ?? Use()
                    let programs = use.blockedBy + (use.busyPaths[item.originalPath] ?? [])
                    if !programs.isEmpty { return Self.inUse(programs) }
                    try pathGuard.check(item.originalPath)
                    let bytes = Sizer.measure(item.originalPath)?.bytes ?? 0
                    try moveRecorded(item.originalPath, bytes: bytes, findingID: item.findingID,
                                     name: item.name + " (newer copy)", in: row)
                    report.notes.append("\(item.name): a newer copy had been made since. It's in the Trash and listed in History.")
                }
                try FileManager.default.moveItem(atPath: item.trashPath, toPath: item.originalPath)
                cleanups[row].items[column].state = .putBack
                return nil
            } catch let stop as Stop {
                return stop.reason
            } catch {
                return Self.explain(error)
            }
        }
    }

    // MARK: Delete for good

    /// Permanently deletes items Fettle moved to the Trash. Nothing else in the Trash is touched.
    public func deleteForGood(cleanup id: Cleanup.ID, item only: TrashedItem.ID? = nil) -> Report {
        change(id, only, where: { $0 == .inTrash || $0 == .deleting }) { row, column, _ in
            let item = cleanups[row].items[column]
            switch presence(of: item) {
            case .gone:
                cleanups[row].items[column].state = item.state == .deleting ? .deleted : .gone
                return nil
            case .unknown(let error): return Self.explain(error)
            case .there: break
            }
            cleanups[row].items[column].state = .deleting
            do {
                try store.save(cleanups)
            } catch {
                cleanups[row].items[column].state = item.state
                return "Nothing was deleted, because Fettle couldn't save its history. \(error.localizedDescription)"
            }
            do {
                do {
                    try FileManager.default.removeItem(atPath: item.trashPath)
                } catch {
                    // Go modules and some other caches are read-only until told otherwise.
                    Self.makeFoldersWritable(item.trashPath)
                    try FileManager.default.removeItem(atPath: item.trashPath)
                }
                cleanups[row].items[column].state = .deleted
                return nil
            } catch {
                return "Only part of it was deleted, so it can't be put back. You can finish deleting it in History. \(error.localizedDescription)"
            }
        }
    }

    // MARK: Helpers

    private func change(_ id: Cleanup.ID, _ only: TrashedItem.ID?, where applies: (TrashedItem.State) -> Bool,
                        _ action: (_ row: Int, _ column: Int, _ report: inout Report) -> String?) -> Report {
        var report = Report()
        if let problem = prepare() { return Report(problems: [problem]) }
        guard let row = cleanups.firstIndex(where: { $0.id == id }) else { return report }
        for column in cleanups[row].items.indices {
            let item = cleanups[row].items[column]
            guard applies(item.state), only == nil || item.id == only else { continue }
            if let reason = action(row, column, &report) { report.problems.append(Problem(name: item.name, reason: reason)) }
            do {
                try store.save(cleanups)
            } catch {
                report.problems.append(Problem(name: "History", reason: "Fettle couldn't save its history. \(error.localizedDescription)"))
                break
            }
        }
        report.cleanup = cleanups[row]
        return report
    }

    private enum Presence { case there, gone, unknown(any Error) }

    /// Whether the exact folder Fettle moved is still directly inside the Trash. Only a clear "it isn't
    /// there" counts as gone. If macOS won't say, the item stays in the history so it can be tried again.
    private func presence(of item: TrashedItem) -> Presence {
        let path = item.trashPath as NSString
        guard path.deletingLastPathComponent == trashCan.folder, !["", ".", ".."].contains(path.lastPathComponent)
        else { return .gone }
        do {
            return item.matches(try Identity(item.trashPath)) ? .there : .gone
        } catch let error as POSIXError where error.code == .ENOENT {
            return .gone
        } catch {
            return .unknown(error)
        }
    }

    private static func makeFoldersWritable(_ path: String) {
        guard let root = strdup(path) else { return }
        defer { free(root) }
        var roots: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let tree = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(tree) }
        while let entry = fts_read(tree) {
            guard Int32(entry.pointee.fts_info) == FTS_D, let info = entry.pointee.fts_statp?.pointee else { continue }
            chmod(entry.pointee.fts_accpath, info.st_mode & 0o7777 | 0o700)
        }
    }

    private static func inUse(_ programs: [String]) -> String {
        "\(programs.formatted()) \(programs.count == 1 ? "is" : "are") using it. Quit first, then try again."
    }

    static func explain(_ error: any Error) -> String {
        switch error as? PathGuard.Refusal {
        case .link: return "It's now a link to somewhere else, so Fettle left it alone."
        case .missing: return "It's already gone."
        case .notYours: return "It belongs to another user or to macOS, so Fettle left it alone."
        case .otherVolume: return "It's on another disk, so Fettle left it alone."
        case .malformed, .outsideAllowedPlaces, .protected:
            return "It's not in a place Fettle is allowed to change."
        case nil: return error.localizedDescription
        }
    }
}

/// Tells one folder from another, even if they share a name. Survives moves and restarts.
struct Identity {
    let inode: UInt64
    let created: Int64

    init(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        inode = UInt64(info.st_ino)
        created = Int64(info.st_birthtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_birthtimespec.tv_nsec)
    }

    /// Asks the file system where a folder is now.
    static func path(of inode: UInt64, near folder: String) -> String? {
        var info = stat()
        guard stat(folder, &info) == 0 else { return nil }
        let descriptor = open("/.vol/\(info.st_dev)/\(inode)", O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

extension TrashedItem {
    func matches(_ identity: Identity?) -> Bool {
        guard let identity else { return false }
        return identity.inode == inode && (created == nil || identity.created == created)
    }
}
