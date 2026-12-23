import Foundation

/// One entry in `projects.json`: a folder that a tool fills inside a project, and how to get it back.
public struct ProjectKind: Codable, Sendable, Identifiable {
    public struct Restore: Codable, Sendable {
        /// Only applies when this file is in the project. Left out if it always applies.
        public let file: String?
        public let run: String
    }

    public let id: String
    public let folder: String
    /// Proof that a tool made the folder: at least one of these is next to it.
    public let beside: [String]
    /// More proof: all of these are in it.
    public let inside: [String]?
    public let consequence: Consequence
    public let what: String
    public let restore: [Restore]?
    /// Said when no `restore` entry applies.
    public let otherwise: String?

    public static func load() throws -> [ProjectKind] {
        try JSONDecoder().decode([ProjectKind].self, from: Data(PackageResources.projects_json))
    }
}

/// Finds projects nobody has touched for a while, and the folders in them that tools can make again.
public struct ProjectScanner: Sendable {
    public let kinds: [ProjectKind]
    public let pathGuard: PathGuard
    /// Folders to search as well as the usual ones.
    public var extraFolders: [String]
    public var minimumBytes: Int64
    /// Projects with changes in this many days are left out.
    public static let restDays = 30

    public init(home: URL, kinds: [ProjectKind], extraFolders: [String] = [], minimumBytes: Int64 = 5_000_000) {
        self.kinds = kinds
        self.extraFolders = extraFolders
        self.minimumBytes = minimumBytes
        pathGuard = PathGuard(home: home)
    }

    struct Folder: Sendable {
        let path: String
        let kind: ProjectKind
    }

    struct Project: Sendable {
        let root: String
        var changed: Date
        var folders: [Folder] = []
    }

    // MARK: Find

    /// Everything directly in home, except hidden folders, media, and the three folders macOS asks about.
    /// Those are only searched when someone adds them.
    var searchFolders: [String] {
        let home = pathGuard.home
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        let usual = names.filter {
            let name = $0.lowercased()
            return !name.hasPrefix(".") && !PathGuard.notProjects.contains(name) && !["desktop", "documents", "downloads"].contains(name)
        }.sorted().map { home + "/" + $0 }
        // An added folder inside one that's searched anyway would list its projects twice.
        return (usual + extraFolders).reduce(into: []) { folders, folder in
            if !folders.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) { folders.append(folder) }
        }
    }

    /// The real path of a folder someone wants searched, or nil if nothing in it could be offered anyway.
    public func searchable(_ folder: String) -> String? {
        guard let pointer = realpath(folder, nil) else { return nil }
        defer { free(pointer) }
        let path = String(cString: pointer)
        guard path.hasPrefix(pathGuard.home + "/") else { return nil }
        let parts = path.dropFirst(pathGuard.home.count + 1).lowercased().split(separator: "/").map(String.init)
        return PathGuard.notProjects.contains(parts[0]) || parts.contains { $0.hasPrefix(".") } ? nil : path
    }

    func projects() -> [Project] {
        var found: [String: Project] = [:]
        for folder in searchFolders { search(folder, into: &found) }
        return found.values.filter { !$0.folders.isEmpty }.sorted { $0.root < $1.root }
    }

    /// A project is a git repository, or else the outermost folder with a project file such as `package.json`.
    private func search(_ folder: String, into found: inout [String: Project]) {
        guard let start = strdup(folder) else { return }
        defer { free(start) }
        var starts: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let tree = fts_open(&starts, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(tree) }

        let manifests = Set(kinds.flatMap(\.beside))
        var roots: [(level: Int, path: String)] = []
        var visited = 0
        while let entry = fts_read(tree) {
            visited += 1
            if visited % 512 == 0, Task.isCancelled { return }
            let level = Int(entry.pointee.fts_level)
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                let path = String(cString: entry.pointee.fts_path)
                let name = (path as NSString).lastPathComponent
                if PathGuard.projectFolders.contains(name.lowercased()), let root = roots.last?.path {
                    if let kind = kind(of: path) {
                        found[root]!.changed = max(found[root]!.changed, Self.newest(in: path))
                        if (try? pathGuard.check(path, in: .project)) != nil, !Git.mayTrack(path, root: root) {
                            found[root]!.folders.append(Folder(path: path, kind: kind))
                        }
                        fts_set(tree, entry, FTS_SKIP)
                        continue
                    }
                }
                if level > 0, name.hasPrefix(".") || name == "node_modules" || PathGuard.isPackage(name) {
                    fts_set(tree, entry, FTS_SKIP)
                    continue
                }
                let isRepository = Self.exists(path + "/.git")
                if isRepository || roots.isEmpty && manifests.contains(where: { Self.exists(path + "/" + $0) }) {
                    roots.append((level, path))
                    found[path] = Project(root: path, changed: isRepository ? Git.lastUsed(path) : .distantPast)
                }
            case FTS_DP:
                if roots.last?.level == level { roots.removeLast() }
            case FTS_F:
                guard let root = roots.last?.path, let info = entry.pointee.fts_statp?.pointee else { continue }
                let date = Self.date(info)
                if date > found[root]!.changed, !String(cString: entry.pointee.fts_path).hasSuffix("/.DS_Store") {
                    found[root]!.changed = date
                }
            default:
                break
            }
        }
    }

    /// The kind of folder this is, if there's proof that a tool made it.
    func kind(of path: String) -> ProjectKind? {
        let name = (path as NSString).lastPathComponent, parent = (path as NSString).deletingLastPathComponent
        return kinds.first { kind in
            kind.folder.caseInsensitiveCompare(name) == .orderedSame
                && kind.beside.contains { Self.exists(parent + "/" + $0) }
                && (kind.inside ?? []).allSatisfy { Self.exists(path + "/" + $0) }
        }
    }

    // MARK: Dates

    /// Installing or building counts as using the project.
    private static func newest(in folder: String) -> Date {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return ([folder] + names.map { folder + "/" + $0 }).map(date).max() ?? .distantFuture
    }

    static func date(_ path: String) -> Date {
        var info = stat()
        return lstat(path, &info) == 0 ? date(info) : .distantPast
    }

    /// A file that was just downloaded can carry an old modification date, so its creation date counts too.
    private static func date(_ info: stat) -> Date {
        Date(timeIntervalSince1970: TimeInterval(max(info.st_mtimespec.tv_sec, info.st_birthtimespec.tv_sec)))
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    // MARK: Scan

    public func scan(running: Running, now: Date = Date()) -> AsyncStream<ScanEvent> {
        let limit = now.addingTimeInterval(-Double(Self.restDays) * 86_400)
        return ScanEvent.stream({ report in
            let all = projects()
            report(.recent(all.count { $0.changed > limit }))
            return all.filter { $0.changed <= limit }.sorted { $0.changed < $1.changed }
        }) { measure($0, running: running) }
    }

    private func measure(_ project: Project, running: Running) -> Finding? {
        var parts: [Finding.Part] = []
        var shared: Int64 = 0
        var unreadable = 0
        var steps: [String] = [], warnings: [String] = []
        var consequence = Consequence.rebuilds
        for folder in project.folders {
            guard let size = Sizer.measure(folder.path, isCancelled: { Task.isCancelled }) else { return nil }
            shared += size.sharedBytes
            unreadable += size.unreadable
            guard size.bytes + size.sharedBytes > 0 else { continue }
            parts.append(.init(path: folder.path, bytes: size.bytes, note: folder.kind.what))
            consequence = max(consequence, folder.kind.consequence)

            let parent = (folder.path as NSString).deletingLastPathComponent
            let restore = folder.kind.restore?.first { step in
                step.file.map { Self.exists(parent + "/" + $0) || Self.exists(project.root + "/" + $0) } ?? true
            }
            if let restore {
                // In a repository with many packages, a lock file at the top covers all of them.
                let atTop = restore.file.map { !Self.exists(parent + "/" + $0) } ?? (parent == project.root)
                let place = atTop || parent == project.root ? "" : " in " + parent.dropFirst(project.root.count + 1)
                steps.append("`\(restore.run)`\(place)")
            } else if let warning = folder.kind.otherwise {
                warnings.append(warning)
            }
        }
        func unique(_ lines: [String]) -> [String] { lines.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        steps = unique(steps)
        var ifRemoved = steps.isEmpty ? "They're made again the next time you build or run the project."
            : "The project won't run until you get these back. To do that, open the project folder in Terminal and run \(steps.prefix(4).formatted())."
        if steps.count > 4 { ifRemoved += " \(steps.count - 4) other folders in it need the same." }
        ifRemoved = ([ifRemoved] + unique(warnings)).joined(separator: " ")

        let finding = Finding(
            id: Self.idPrefix + project.root, place: .project, name: (project.root as NSString).lastPathComponent,
            consequence: consequence,
            what: "Files that tools downloaded or built for this project. Your own code isn't part of this.",
            ifRemoved: ifRemoved, changed: project.changed, parts: parts.sorted { $0.bytes > $1.bytes },
            sharedBytes: shared, unreadable: unreadable, blockedBy: running.use(ofProject: project.root).blockedBy)
        return finding.bytes >= minimumBytes ? finding : nil
    }

    static let idPrefix = "project/"

    /// Checks again right before something is moved.
    public func use(of id: Finding.ID, running: Running) -> Use {
        running.use(ofProject: String(id.dropFirst(Self.idPrefix.count)))
    }
}

/// Reads what it needs from a repository's files. It never runs git, because a repository's
/// settings can make git run other programs.
enum Git {
    /// Whether any file in this folder may be saved in git. Those folders are left alone.
    static func mayTrack(_ path: String, root: String) -> Bool {
        guard let folder = folder(root) else { return false }
        guard ProjectScanner.exists(folder + "/index") else { return false }
        guard let index = try? Data(contentsOf: URL(fileURLWithPath: folder + "/index"), options: .mappedIfSafe),
              index.count >= 12, index.prefix(4) == Data("DIRC".utf8) else { return true }
        // Version 4 shortens the paths, so they can't be searched for.
        guard index[index.startIndex + 7] < 4 else { return true }
        let inside = String(path.dropFirst(root.count + 1)) + "/"
        return index.range(of: Data(inside.utf8)) != nil
            || index.range(of: Data(inside.decomposedStringWithCanonicalMapping.utf8)) != nil
            || index.range(of: Data(inside.precomposedStringWithCanonicalMapping.utf8)) != nil
    }

    /// Commits, pulls, and an editor that has the project open all change these.
    static func lastUsed(_ root: String) -> Date {
        guard let folder = folder(root) else { return .distantFuture }
        return ["HEAD", "index", "logs/HEAD", "FETCH_HEAD"].map { ProjectScanner.date(folder + "/" + $0) }.max()!
    }

    /// Usually `.git`, but in a worktree or submodule that's a small file saying where the real one is.
    private static func folder(_ root: String) -> String? {
        let path = root + "/.git"
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        if info.st_mode & S_IFMT == S_IFDIR { return path }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), text.hasPrefix("gitdir: ") else { return nil }
        let target = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
        return target.hasPrefix("/") ? target : root + "/" + target
    }
}
