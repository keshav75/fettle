import Foundation

/// Something Fettle found, with everything a person needs to decide about it.
public struct Finding: Identifiable, Sendable, Hashable {
    public struct Part: Sendable, Hashable {
        public let path: String
        public let bytes: Int64
        /// What this one folder is, when the item is made of different kinds of things.
        public let note: String?
        public init(path: String, bytes: Int64, note: String? = nil) {
            self.path = path
            self.bytes = bytes
            self.note = note
        }
    }

    /// Something that stays, and why.
    public struct Left: Sendable, Hashable {
        public let path: String
        public let reason: String
        public init(path: String, reason: String) {
            self.path = path
            self.reason = reason
        }
    }

    public let id: String
    public let place: Place
    public private(set) var name: String
    public let consequence: Consequence
    public private(set) var what: String
    public private(set) var ifRemoved: String
    /// When anything in a project last changed, or when an app was last opened.
    public let changed: Date?
    public private(set) var parts: [Part]
    /// What someone made or saved in an app. Never moved unless they ask for it.
    public private(set) var data: [Part]
    public let left: [Left]
    /// Only Finder can remove this app, because it needs an administrator.
    public private(set) var needsFinder: Bool
    public var sharedBytes: Int64
    public var unreadable: Int
    /// Open apps or tools that are using this. Empty means it can be moved now.
    public var blockedBy: [String]
    public var bytes: Int64 { parts.reduce(0) { $0 + $1.bytes } }
    public var dataBytes: Int64 { data.reduce(0) { $0 + $1.bytes } }
    public var canBeMoved: Bool { blockedBy.isEmpty && !needsFinder }

    public func withData() -> Finding {
        var all = self
        all.parts += data
        all.data = []
        return all
    }

    /// The same app after it was removed in Finder, or nil if it left nothing behind.
    func leftovers() -> Finding? {
        var rest = self
        rest.parts.removeFirst()
        rest.needsFinder = false
        rest.name += " leftovers"
        rest.what = "Files from an app you've removed."
        rest.ifRemoved = "If you install the app again, it starts fresh."
        return rest.parts.isEmpty && rest.data.isEmpty ? nil : rest
    }

    public init(id: String, place: Place = .cache, name: String, consequence: Consequence, what: String, ifRemoved: String,
                changed: Date? = nil, parts: [Part], data: [Part] = [], left: [Left] = [], needsFinder: Bool = false, sharedBytes: Int64 = 0, unreadable: Int = 0, blockedBy: [String] = []) {
        self.id = id
        self.place = place
        self.name = name
        self.consequence = consequence
        self.what = what
        self.ifRemoved = ifRemoved
        self.changed = changed
        self.parts = parts
        self.data = data
        self.left = left
        self.needsFinder = needsFinder
        self.sharedBytes = sharedBytes
        self.unreadable = unreadable
        self.blockedBy = blockedBy
    }

    /// The same item with only some of its folders, or nil if none are left.
    public func keeping(_ paths: Set<String>) -> Finding? {
        var rest = self
        rest.parts.removeAll { !paths.contains($0.path) }
        return rest.parts.isEmpty ? nil : rest
    }
}

/// A place worth measuring, before its size is known.
struct Candidate: Sendable {
    let id: String
    let name: String
    let rule: Rule
    let folder: String?
    var paths: [String]
}

public enum ScanEvent: Sendable {
    case started(total: Int)
    /// One more place was measured. The finding is nil when it was too small to list.
    case measured(Finding?)
    /// Projects that were left out because they changed recently.
    case recent(Int)

    /// Measures four places at a time in the background and reports each as soon as it's done.
    static func stream<Item: Sendable>(_ find: @escaping @Sendable (_ report: (ScanEvent) -> Void) -> [Item],
                                       measure: @escaping @Sendable (Item) -> Finding?) -> AsyncStream<ScanEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                var waiting = find { continuation.yield($0) }[...]
                continuation.yield(.started(total: waiting.count))
                await withTaskGroup(of: Finding?.self) { group in
                    for _ in 0..<4 {
                        if let next = waiting.popFirst() { group.addTask { measure(next) } }
                    }
                    while let finding = await group.next() {
                        if Task.isCancelled { break }
                        continuation.yield(.measured(finding))
                        if let next = waiting.popFirst() { group.addTask { measure(next) } }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public struct Scanner: Sendable {
    public let rules: [Rule]
    public let pathGuard: PathGuard
    public var minimumBytes: Int64
    let appName: @Sendable (String) -> String

    public init(home: URL, rules: [Rule], minimumBytes: Int64 = 5_000_000,
                appName: @escaping @Sendable (String) -> String = AppNames.readable) {
        self.rules = rules
        self.minimumBytes = minimumBytes
        self.appName = appName
        pathGuard = PathGuard(home: home)
    }

    /// Finds places to measure. Rules run in order and the first one to claim a path keeps it,
    /// so nothing is ever listed or counted twice.
    func candidates() -> [Candidate] {
        var claimed: [String] = []
        var found: [Candidate] = []
        for rule in rules {
            var mine: [Candidate] = []
            for match in rule.paths.flatMap({ Glob.expand($0, home: pathGuard.home) }) {
                if let folder = match.wildcard, (rule.exclude ?? []).contains(where: { Glob.matches(folder, $0) }) {
                    continue
                }
                if let sibling = rule.requiresSibling {
                    let parent = (match.path as NSString).deletingLastPathComponent
                    guard FileManager.default.fileExists(atPath: parent + "/" + sibling) else { continue }
                }
                guard !claimed.contains(where: { Self.overlaps($0, match.path) }) else { continue }
                guard (try? pathGuard.check(match.path)) != nil else { continue }
                claimed.append(match.path)

                let folder = rule.perMatch == true ? match.wildcard : nil
                let id = folder.map { rule.id + "/" + $0 } ?? rule.id
                if let index = mine.firstIndex(where: { $0.id == id }) {
                    mine[index].paths.append(match.path)
                } else {
                    let name = folder.map { rule.name.replacingOccurrences(of: "{app}", with: appName($0)) } ?? rule.name
                    mine.append(Candidate(id: id, name: name, rule: rule, folder: folder, paths: [match.path]))
                }
            }
            found += mine
        }
        return found
    }

    static func overlaps(_ a: String, _ b: String) -> Bool {
        let a = a.lowercased(), b = b.lowercased()
        return a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    /// Scans in the background and reports each place as soon as it's measured.
    public func scan(running: Running) -> AsyncStream<ScanEvent> {
        ScanEvent.stream({ _ in candidates() }) { measure($0, running: running) }
    }

    private func measure(_ candidate: Candidate, running: Running) -> Finding? {
        let use = running.use(of: candidate.rule, folder: candidate.folder, paths: candidate.paths)
        var parts: [Finding.Part] = []
        var shared: Int64 = 0
        var unreadable = 0
        for path in candidate.paths where use.busyPaths[path] == nil {
            guard let size = Sizer.measure(path, isCancelled: { Task.isCancelled }) else { return nil }
            shared += size.sharedBytes
            unreadable += size.unreadable
            if size.bytes + size.sharedBytes > 0 { parts.append(.init(path: path, bytes: size.bytes)) }
        }
        let finding = Finding(
            id: candidate.id, name: candidate.name, consequence: candidate.rule.consequence,
            what: candidate.rule.what, ifRemoved: candidate.rule.ifRemoved, parts: parts,
            sharedBytes: shared, unreadable: unreadable, blockedBy: use.blockedBy)
        return finding.bytes >= minimumBytes ? finding : nil
    }

    /// Checks again what's in use, right before something is moved.
    public func use(of id: Finding.ID, paths: [String], running: Running) -> Use {
        let pieces = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard let rule = rules.first(where: { $0.id == pieces[0] }) else { return Use() }
        return running.use(of: rule, folder: pieces.count > 1 ? pieces[1] : nil, paths: paths)
    }
}
