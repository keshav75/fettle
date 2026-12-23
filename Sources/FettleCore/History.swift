import Foundation

/// One folder that Fettle moved to the Trash.
public struct TrashedItem: Codable, Sendable, Identifiable, Hashable {
    public enum State: String, Codable, Sendable {
        /// Written down just before moving, so a crash can't leave a move without a record.
        case moving
        case inTrash
        /// Permanent deletion has started. Some of it may be gone, so it can't be put back.
        case deleting
        case putBack, deleted
        /// No longer in the Trash, for example because it was emptied in Finder.
        case gone
    }

    public let id: UUID
    public let findingID: String
    /// Missing in histories written before projects were added.
    public let place: Place?
    public let name: String
    public let originalPath: String
    public var trashPath: String
    public let bytes: Int64
    /// Together these identify the exact folder, so another one with the same name is never touched.
    public var inode: UInt64
    public var created: Int64?
    /// macOS put it in a Trash other than the usual one, as it can for folders kept in iCloud.
    public var isElsewhere: Bool?
    /// The copy that was in the way when something was put back. "Put All Back" leaves it alone,
    /// or pressing it twice would swap the two copies.
    public let wasReplaced: Bool?
    public var state: State

    public init(id: UUID = UUID(), findingID: String, place: Place = .cache, name: String, originalPath: String, trashPath: String = "",
                bytes: Int64, inode: UInt64, created: Int64?, wasReplaced: Bool? = nil, state: State) {
        self.id = id
        self.findingID = findingID
        self.place = place
        self.name = name
        self.originalPath = originalPath
        self.trashPath = trashPath
        self.bytes = bytes
        self.inode = inode
        self.created = created
        self.wasReplaced = wasReplaced
        self.state = state
    }
}

/// One press of "Move to Trash".
public struct Cleanup: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let date: Date
    public var items: [TrashedItem]

    public init(id: UUID = UUID(), date: Date = Date(), items: [TrashedItem] = []) {
        self.id = id
        self.date = date
        self.items = items
    }

    public var inTrash: [TrashedItem] { items.filter { $0.state == .inTrash } }
    public var canPutAllBack: Bool { inTrash.contains { $0.wasReplaced != true } }
    public var deletable: [TrashedItem] { items.filter { $0.state == .inTrash || $0.state == .deleting } }
    public var bytesInTrash: Int64 { inTrash.reduce(0) { $0 + $1.bytes } }
}

/// Saves what was moved and where, so undo works after a restart.
struct HistoryStore: Sendable {
    let file: URL

    /// An empty list only when there really is no history. A file that can't be read is an error,
    /// so it's never mistaken for "no history" and overwritten.
    func read() throws -> [Cleanup] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([Cleanup].self, from: data)
    }

    /// Like `read`, but keeps a damaged file aside for recovery and starts again. Only call it while holding the lock.
    func load() throws -> [Cleanup] {
        do {
            return try read()
        } catch is DecodingError {}
        let copy = file.deletingLastPathComponent().appendingPathComponent("history-damaged-\(UUID().uuidString).json")
        try FileManager.default.moveItem(at: file, to: copy)
        return []
    }

    func save(_ cleanups: [Cleanup]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(cleanups).write(to: file, options: .atomic)
    }

    /// Held for as long as this copy of Fettle runs, so two copies can't overwrite each other's history.
    final class Lock: Sendable {
        private let descriptor: Int32
        fileprivate init(_ descriptor: Int32) { self.descriptor = descriptor }
        deinit {
            // Closing alone isn't enough if another process was given a copy of this file.
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
    }

    /// Returns nil if another copy holds the lock. One that's just quitting gets a second to let go.
    func lock() throws -> Lock? {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        for attempt in 0..<20 {
            if attempt > 0 { usleep(50_000) }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return Lock(descriptor) }
        }
        close(descriptor)
        return nil
    }
}
