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
    /// Nothing more can be moved now, so there's no point in trying the rest.
    var mustStop = false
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

    public init(home: URL, applications: String = "/Applications", trashCan: any TrashCan, historyFile: URL) {
        pathGuard = PathGuard(home: home, applications: applications)
        self.trashCan = trashCan
        store = HistoryStore(file: historyFile)
    }

    /// A reason Fettle can't change anything right now, or nil if all is well.
    public func check() -> Problem? { prepare() }

    /// Newest first. Also notices items that have left the Trash since last time.
    public func history() -> [Cleanup] {
        guard prepare() == nil else { return (try? store.read()) ?? [] }
        finishInterruptedMoves()
        let before = cleanups
        for (row, cleanup) in cleanups.enumerated() {
            for (column, item) in cleanup.items.enumerated() where item.state == .inTrash || item.state == .deleting {
                if case .gone = presence(of: item) { cleanups[row].items[column].state = Self.stateOnceGone(item) }
            }
        }
        if cleanups != before { try? store.save(cleanups) }
        return cleanups
    }

    /// What must have happened to an item that has left the Trash.
    private static func stateOnceGone(_ item: TrashedItem) -> TrashedItem.State {
        if item.state == .deleting { return .deleted }
        return item.matches(try? Identity(item.originalPath)) ? .putBack : .gone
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

    /// Calls with the same `id` add to the same cleanup.
    public func moveToTrash(_ findings: [Finding], use: [Finding.ID: Use] = [:], into id: Cleanup.ID = UUID()) -> Report {
        var report = Report()
        if let problem = prepare() { return Report(problems: [problem], mustStop: true) }
        if !cleanups.contains(where: { $0.id == id }) { cleanups.insert(Cleanup(id: id), at: 0) }
        let row = cleanups.firstIndex { $0.id == id }!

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
                    try pathGuard.check(part.path, in: finding.place)
                    try moveRecorded(part.path, bytes: part.bytes, findingID: finding.id, place: finding.place,
                                     name: finding.name, in: row)
                } catch let stop as Stop {
                    report.problems.append(Problem(name: finding.name, reason: stop.reason))
                    report.mustStop = true
                    break moving
                } catch {
                    let isApp = finding.place == .app && part == finding.parts.first && part.path.hasSuffix(".app")
                    report.problems.append(Problem(name: finding.name, reason: isApp && !(error is PathGuard.Refusal)
                        ? "macOS didn't let Fettle move this app, so its files were left alone too. You can drag it to the Trash in Finder, or allow Fettle in System Settings > Privacy & Security > App Management."
                        : Self.explain(error)))
                    // An app without its settings would be worse than leaving both.
                    if isApp { continue moving }
                }
            }
        }
        if cleanups[row].items.isEmpty {
            cleanups.remove(at: row)
            try? store.save(cleanups)
        } else {
            report.cleanup = cleanups[row]
        }
        return report
    }

    /// The history can't be saved any more, so carrying on would mean moves that can't be undone.
    private struct Stop: Error { let reason: String }

    /// Writes down the move, makes it, then writes down where it went.
    private func moveRecorded(_ path: String, bytes: Int64, findingID: String, place: Place, name: String,
                              wasReplaced: Bool? = nil, in row: Int) throws {
        let identity = try Identity(path)
        let item = TrashedItem(findingID: findingID, place: place, name: name, originalPath: path, bytes: bytes, inode: identity.inode,
                               created: identity.created, wasReplaced: wasReplaced, state: .moving)
        cleanups[row].items.append(item)
        let column = cleanups[row].items.count - 1
        do {
            try store.save(cleanups)
        } catch {
            cleanups[row].items.remove(at: column)
            throw Stop(reason: "Fettle stopped because it couldn't save its undo history. \(error.localizedDescription)")
        }

        do {
            var moved = item
            moved.trashPath = try trashCan.trash(path)
            moved.state = .inTrash
            if case .gone = presence(of: moved), let there = try? Identity(moved.trashPath) {
                // Some folders, such as ones kept in iCloud, can have a Trash of their own. macOS says exactly where it went.
                (moved.inode, moved.created, moved.isElsewhere) = (there.inode, there.created, true)
            }
            cleanups[row].items[column] = moved
        } catch {
            // An error doesn't always mean nothing happened, so look before forgetting about it.
            if let settled = settle(item) { cleanups[row].items[column] = settled } else { cleanups[row].items.remove(at: column) }
            try? store.save(cleanups)
            throw error
        }
        do {
            try store.save(cleanups)
        } catch {
            // Undo this move now, because it might not be possible later.
            if (try? FileManager.default.moveItem(atPath: cleanups[row].items[column].trashPath, toPath: path)) != nil {
                cleanups[row].items.remove(at: column)
            }
            throw Stop(reason: "Fettle stopped because it couldn't save its undo history. \(error.localizedDescription)")
        }
    }

    /// Sorts out moves that were cut short by a crash or a power cut.
    private func finishInterruptedMoves() {
        let before = cleanups
        for row in cleanups.indices {
            cleanups[row].items = cleanups[row].items.compactMap { $0.state == .moving ? settle($0) : $0 }
        }
        cleanups.removeAll { $0.items.isEmpty }
        if cleanups != before { try? store.save(cleanups) }
    }

    /// Finds out where an item with an unfinished move is. Nil means it never moved.
    /// If macOS won't say, the item stays as it is, to be tried again later.
    private func settle(_ item: TrashedItem) -> TrashedItem? {
        if item.matches(try? Identity(item.originalPath)) { return nil }
        var item = item
        let likely = trashCan.folder + "/" + (item.originalPath as NSString).lastPathComponent
        do {
            item.trashPath = item.matches(try? Identity(likely)) ? likely
                : try Identity.path(of: item.inode, near: pathGuard.home) ?? ""
            if Self.isInsideATrash(item.trashPath), case .gone = presence(of: item) { item.isElsewhere = true }
        } catch {
            return item
        }
        switch presence(of: item) {
        case .there: item.state = .inTrash
        case .gone: item.state = .gone
        case .unknown: break
        }
        return item
    }

    // MARK: Put back

    public func putBack(cleanup id: Cleanup.ID, item only: TrashedItem.ID? = nil,
                        use: [Finding.ID: Use] = [:]) -> Report {
        change(id, only, where: { $0.state == .inTrash && (only != nil || $0.wasReplaced != true) }) { row, column, report in
            let item = cleanups[row].items[column]
            switch presence(of: item) {
            case .gone:
                cleanups[row].items[column].state = Self.stateOnceGone(item)
                return "It's no longer in the Trash, so there's nothing to put back."
            case .unknown(let error): return Self.explain(error)
            case .there: break
            }
            do {
                let place = item.place ?? .cache
                try pathGuard.checkPlace(item.originalPath, in: place)
                let parent = (item.originalPath as NSString).deletingLastPathComponent
                if place == .project, !FileManager.default.fileExists(atPath: parent) {
                    return "The project it belongs to has been moved or deleted, so there's nowhere to put it back."
                }
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)

                // The app may have started a new cache since. The one being put back wins, and the other
                // one is moved to the Trash like anything else, so it can be put back too.
                if (try? Identity(item.originalPath)) != nil {
                    let use = use[item.findingID] ?? Use()
                    let programs = use.blockedBy + (use.busyPaths[item.originalPath] ?? [])
                    if !programs.isEmpty { return Self.inUse(programs) }
                    try pathGuard.check(item.originalPath, in: place)
                    let bytes = Sizer.measure(item.originalPath)?.bytes ?? 0
                    try moveRecorded(item.originalPath, bytes: bytes, findingID: item.findingID, place: place,
                                     name: item.name, wasReplaced: true, in: row)
                    report.notes.append("\(item.name): another copy was in its place. That one is now in the Trash and listed in History.")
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
        change(id, only, where: { $0.state == .inTrash || $0.state == .deleting }) { row, column, _ in
            let item = cleanups[row].items[column]
            switch presence(of: item) {
            case .gone:
                cleanups[row].items[column].state = Self.stateOnceGone(item)
                return nil
            case .unknown(let error): return Self.explain(error)
            case .there: break
            }
            if item.isElsewhere == true, !Self.isInsideATrash(item.trashPath) { return "Fettle can't tell whether it's still in a Trash. You can delete it in Finder." }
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
                return "It couldn't be fully deleted. Some of it may already be gone, so it can't be put back. You can finish deleting it in History. \(error.localizedDescription)"
            }
        }
    }

    // MARK: Helpers

    private func change(_ id: Cleanup.ID, _ only: TrashedItem.ID?, where applies: (TrashedItem) -> Bool,
                        _ action: (_ row: Int, _ column: Int, _ report: inout Report) -> String?) -> Report {
        var report = Report()
        if let problem = prepare() { return Report(problems: [problem]) }
        guard let row = cleanups.firstIndex(where: { $0.id == id }) else { return report }
        for column in cleanups[row].items.indices {
            let item = cleanups[row].items[column]
            guard applies(item), only == nil || item.id == only else { continue }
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
        guard path.isAbsolutePath, !["", "/", ".", ".."].contains(path.lastPathComponent) else { return .gone }
        do {
            // Compares the folders themselves, because one folder can be spelled in more than one way.
            guard try item.isElsewhere == true || Self.folder(path.deletingLastPathComponent) == Self.folder(trashCan.folder) else { return .gone }
            return item.matches(try Identity(item.trashPath)) ? .there : .gone
        } catch let error as POSIXError where error.code == .ENOENT {
            return .gone
        } catch {
            return .unknown(error)
        }
    }

    private static func isInsideATrash(_ path: String) -> Bool {
        (path as NSString).deletingLastPathComponent.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    private static func folder(_ path: String) throws -> [UInt64] {
        var info = stat()
        guard stat(path, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return [UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)]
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

    /// Asks the file system where a folder is now. Nil means it no longer exists.
    static func path(of inode: UInt64, near folder: String) throws -> String? {
        func failure() -> POSIXError { POSIXError(.init(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard stat(folder, &info) == 0 else { throw failure() }
        let descriptor = open("/.vol/\(info.st_dev)/\(inode)", O_EVTONLY)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw failure()
        }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { throw failure() }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

extension TrashedItem {
    func matches(_ identity: Identity?) -> Bool {
        guard let identity else { return false }
        return identity.inode == inode && (created == nil || identity.created == created)
    }
}
