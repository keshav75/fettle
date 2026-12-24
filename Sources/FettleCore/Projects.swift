import Foundation

/// One entry in `projects.json`: a folder that a tool fills inside a project, and how to get it back.
public struct ProjectKind: Codable, Sendable, Identifiable {
    public struct Restore: Codable, Sendable {
        /// Only applies when this file is in the project. Left out if it always applies.
        public let file: String?
        /// Only applies when that file has this text in it.
        public let containing: String?
        public let run: String
    }
    public struct Fallback: Codable, Sendable {
        public let run: String?
        public let note: String
    }

    public let id: String
    public let folder: String
    /// Proof that a tool made the folder: at least one of these is next to it.
    public let beside: [String]
    /// More proof: at least one of these is in it.
    public let inside: [String]?
    /// What the tool itself puts at the top of the folder. A name ending in "/" is a folder.
    /// Any other name means someone keeps their own files there, unless one of the next two says otherwise.
    public let only: [String]?
    /// Other folders are fine if they have this in them, such as a package's `package.json`.
    public let eachHas: String?
    /// The tool's own list of what it put here. If it's there, other folders have to be on it.
    public let listedIn: String?
    /// The tool itself downloads repositories into this folder. Anywhere else, one means someone's own work.
    public let holdsRepositories: Bool?
    public let consequence: Consequence
    public let what: String
    public let restore: [Restore]?
    /// Used when no `restore` entry applies.
    public let otherwise: Fallback?

    /// Whether the folder has only what the tool puts there, as far as its top level shows.
    func holdsNothingElse(_ path: String) -> Bool {
        guard only != nil || eachHas != nil || listedIn != nil else { return true }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        let listed = listedIn.flatMap { ProjectScanner.exists(path + "/" + $0) ? Self.packages(in: path + "/" + $0) : nil }

        func isPackage(_ name: String) -> Bool {
            guard eachHas != nil || listedIn != nil else { return false }
            let place = path + "/" + name
            // Tools link to packages that are kept elsewhere. Only the link would go.
            if ProjectScanner.isLink(place) { return true }
            guard ProjectScanner.isFolder(place) else { return false }
            if let eachHas, !ProjectScanner.exists(place + "/" + eachHas) { return false }
            return listed?.contains(name) ?? true
        }
        return names.allSatisfy { name in
            let isFolder = ProjectScanner.isFolder(path + "/" + name)
            if only?.contains(where: { $0.hasSuffix("/") ? isFolder && Glob.matches(name, String($0.dropLast())) : Glob.matches(name, $0) }) == true { return true }
            // Packages in a scope, such as `@types`, are one level further down.
            guard isFolder, name.hasPrefix("@") else { return isPackage(name) }
            guard let scoped = try? FileManager.default.contentsOfDirectory(atPath: path + "/" + name) else { return false }
            return scoped.allSatisfy { $0 == ".DS_Store" || $0.hasPrefix(".") && ProjectScanner.isFolder("\(path)/\(name)/\($0)") || isPackage(name + "/" + $0) }
        }
    }

    /// The names in npm's list of packages or CocoaPods' list of pods. Empty if it can't be read, so nothing counts as listed.
    private static func packages(in file: String) -> Set<String> {
        guard let data = FileManager.default.contents(atPath: file) else { return [] }
        if data.first == UInt8(ascii: "{") {
            let list = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["packages"] as? [String: Any]
            return Set((list ?? [:]).keys.filter { $0.hasPrefix("node_modules/") }.map { String($0.dropFirst(13)) })
        }
        // A line such as `  - Firebase/Core (10.0.0):`, where the folder is called Firebase.
        return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).filter { $0.hasPrefix("  - ") }
            .compactMap { $0.dropFirst(4).drop { $0 == "\"" }.split { "/ (\":".contains($0) }.first.map(String.init) })
    }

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
        /// Other projects that use these folders through a link.
        var users: Set<String> = []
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

    /// What a search has come across so far.
    private struct Search {
        var git = Git()
        var found: [String: Project] = [:]
        /// Tool folders that are links, and where they lead.
        var links: [(root: String, target: String)] = []

        /// Settles what can only be known once everything has been searched.
        mutating func finish() {
            for link in links {
                // Two copies of a project can share one `node_modules`. It's in use when either of them is.
                let target = link.target + "/", changed = found[link.root]?.changed ?? .distantPast
                for (root, project) in found where root != link.root {
                    let isShared = project.folders.contains { folder in target.hasPrefix(folder.path + "/") }
                    guard isShared else { continue }
                    found[root]!.changed = max(found[root]!.changed, changed)
                    found[root]!.users.insert((link.root as NSString).lastPathComponent)
                }
            }
            for root in found.keys { found[root]!.folders.removeAll { git.isTrackedFromElsewhere($0.path) } }
        }
    }

    func projects() -> [Project] {
        var search = Search()
        for folder in searchFolders { look(in: folder, &search) }
        search.finish()
        return search.found.values.filter { !$0.folders.isEmpty }.sorted { $0.root < $1.root }
    }

    /// A project is a git repository, or else the outermost folder with a project file such as `package.json`.
    /// Repositories inside a repository are used together, so a change in one counts for all of them.
    private func look(in folder: String, _ search: inout Search) {
        guard let start = strdup(folder) else { return }
        defer { free(start) }
        var starts: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let tree = fts_open(&starts, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(tree) }

        let manifests = Set(kinds.flatMap(\.beside))
        var roots: [(level: Int, path: String)] = []
        var families: [String: [String]] = [:], strays: [String: [String]] = [:]
        let above = Git.repositories(above: folder, home: pathGuard.home).filter { $0 != pathGuard.home }.map { Git.lastUsed($0) }.max()
        defer {
            for (outer, inner) in families {
                let newest = max(([outer] + inner).map { search.found[$0]!.changed }.max()!, above ?? .distantPast)
                for root in [outer] + inner { search.found[root]!.changed = newest }
            }
            // Its own folders may be used by the repositories in it, but not the other way around.
            for (outer, inner) in strays { search.found[outer]!.changed = (inner + [outer]).map { search.found[$0]!.changed }.max()! }
        }
        var visited = 0
        while let entry = fts_read(tree) {
            visited += 1
            if visited % 512 == 0, Task.isCancelled { return }
            let level = Int(entry.pointee.fts_level)
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                let path = String(cString: entry.pointee.fts_path)
                let name = (path as NSString).lastPathComponent
                // If it may be saved in a repository, it's part of the project, so every file in it is looked at below.
                if PathGuard.projectFolders.contains(name.lowercased()), let root = roots.last?.path, let kind = kind(of: path),
                   !search.git.mayTrack(path, home: pathGuard.home) {
                    search.found[root]!.changed = max(search.found[root]!.changed, Self.newest(in: path))
                    if (try? pathGuard.check(path, in: .project)) != nil { search.found[root]!.folders.append(Folder(path: path, kind: kind)) }
                    fts_set(tree, entry, FTS_SKIP)
                    continue
                }
                if name != ".git", Git.isFolder(path) {
                    // Git's own folder can have any name, and its files can be anywhere.
                    search.git.note(folder: path)
                    if let root = roots.last?.path { search.found[root]!.changed = max(search.found[root]!.changed, Git.lastUsed(in: path)) }
                    fts_set(tree, entry, FTS_SKIP)
                    continue
                }
                // Nothing in these is a project, but inside a project a change in one still counts.
                if level > 0, name == ".git" || roots.isEmpty && (name == "node_modules" || PathGuard.isPackage(name)) {
                    fts_set(tree, entry, FTS_SKIP)
                    continue
                }
                let isRepository = Self.exists(path + "/.git")
                if isRepository || roots.isEmpty && manifests.contains(where: { Self.exists(path + "/" + $0) }) {
                    // A stray project file high up doesn't make everything below it one family. A repository does.
                    let outer = roots.first { Self.exists($0.path + "/.git") }?.path
                    if let outer { families[outer, default: []].append(path) } else { families[path, default: []] += [] }
                    if let stray = roots.first?.path, stray != outer { strays[stray, default: []].append(path) }
                    if isRepository { search.git.note(path) }
                    roots.append((level, path))
                    search.found[path] = Project(root: path, changed: isRepository ? Git.lastUsed(path) : .distantPast)
                }
            case FTS_DP:
                if roots.last?.level == level { roots.removeLast() }
            case FTS_F:
                guard let root = roots.last?.path, let info = entry.pointee.fts_statp?.pointee else { continue }
                let date = Self.date(info)
                if date > search.found[root]!.changed, !String(cString: entry.pointee.fts_path).hasSuffix("/.DS_Store") {
                    search.found[root]!.changed = date
                }
            case FTS_SL:
                let path = String(cString: entry.pointee.fts_path)
                guard let root = roots.last?.path, PathGuard.projectFolders.contains((path as NSString).lastPathComponent.lowercased()),
                      let target = realpath(path, nil) else { continue }
                search.links.append((root, String(cString: target)))
                free(target)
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
                && (kind.inside?.contains { Self.exists(path + "/" + $0) } ?? true)
        }
    }

    // MARK: Dates

    /// A quick look, to rule out most projects in use. Everything inside is checked when it's measured.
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

    static func exists(_ path: String) -> Bool { mode(path) != nil }
    static func isFolder(_ path: String) -> Bool { mode(path) == S_IFDIR }
    static func isLink(_ path: String) -> Bool { mode(path) == S_IFLNK }

    private static func mode(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    // MARK: Scan

    public func scan(running: Running, now: Date = Date()) -> AsyncStream<ScanEvent> {
        let limit = Self.limit(now)
        return ScanEvent.stream({ report in
            let all = projects()
            report(.recent(all.count { $0.changed > limit }))
            return all.filter { $0.changed <= limit }.sorted { $0.changed < $1.changed }
        }) { measure($0, limit: limit, minimumBytes: minimumBytes, running: running) }
    }

    private static func limit(_ now: Date) -> Date { now.addingTimeInterval(-Double(restDays) * 86_400) }

    /// Finds the project again from scratch, right before its folders are moved. Nil if it no longer qualifies.
    func rechecked(_ finding: Finding, running: Running, now: Date = Date()) -> Finding? {
        let root = String(finding.id.dropFirst(Self.idPrefix.count))
        let outermost = Git.repositories(above: root, home: pathGuard.home).last { $0 != pathGuard.home } ?? root
        var search = Search()
        look(in: outermost, &search)
        // When someone added a folder inside a repository, only that part was searched the first time.
        if search.found[root] == nil { look(in: root, &search) }
        search.finish()
        let limit = Self.limit(now)
        guard let project = search.found[root], project.changed <= limit else { return nil }
        for case .measured(let fresh?) in measure(project, limit: limit, minimumBytes: 0, running: running) {
            // Measuring a big folder takes a moment, so the quick checks are done once more at the end.
            var git = Git()
            let paths = Set(finding.parts.map(\.path))
            let isStillTrue = Git.repositories(above: root + "/x", home: pathGuard.home).allSatisfy { $0 == pathGuard.home || Git.lastUsed($0) <= limit }
                && fresh.parts.allSatisfy { kind(of: $0.path) != nil && !git.mayTrack($0.path, home: pathGuard.home) }
            return isStillTrue ? fresh.keeping(paths) : nil
        }
        return nil
    }

    private func measure(_ project: Project, limit: Date, minimumBytes: Int64, running: Running) -> [ScanEvent] {
        var parts: [Finding.Part] = []
        var shared: Int64 = 0
        var unreadable = 0
        var steps: [String] = [], warnings: [String] = []
        var consequence = Consequence.rebuilds
        var newest = project.changed
        for folder in project.folders {
            guard let size = Sizer.measure(folder.path, isCancelled: { Task.isCancelled }) else { return [] }
            // An edit deep inside means someone is working in there, even if the rest of the project is quiet.
            if size.newest > limit { return [.measured(nil), .recent(1)] }
            newest = max(newest, size.newest)
            if size.holdsRepository, folder.kind.holdsRepositories != true { continue }
            guard folder.kind.holdsNothingElse(folder.path) else { continue }
            shared += size.sharedBytes
            unreadable += size.unreadable
            guard size.bytes + size.sharedBytes > 0 else { continue }
            parts.append(.init(path: folder.path, bytes: size.bytes, note: folder.kind.what))
            consequence = max(consequence, folder.kind.consequence)

            if let step = restoreStep(folder, root: project.root) {
                steps.append(step)
            } else if let fallback = folder.kind.otherwise {
                if let run = fallback.run { steps.append(Self.step(run, in: (folder.path as NSString).deletingLastPathComponent, root: project.root)) }
                warnings.append(fallback.note)
            }
        }
        func unique(_ lines: [String]) -> [String] { lines.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        steps = unique(steps)
        var ifRemoved = "They're made again the next time you build or run the project."
        if !steps.isEmpty {
            ifRemoved = "The project won't run until you get these back. To do that, open the project folder in Terminal and run \(steps.prefix(4).formatted())."
            if steps.count > 4 { ifRemoved += " \(steps.count - 4) other folders in it need the same." }
        } else if !warnings.isEmpty {
            ifRemoved = "The project won't run until you get these back."
        }
        if !project.users.isEmpty {
            warnings.append("\(project.users.sorted().formatted()) \(project.users.count == 1 ? "uses" : "use") the same files, so \(project.users.count == 1 ? "it stops" : "they stop") working until then too.")
        }
        ifRemoved = ([ifRemoved] + unique(warnings)).joined(separator: " ")

        let finding = Finding(
            id: Self.idPrefix + project.root, place: .project, name: (project.root as NSString).lastPathComponent,
            consequence: consequence,
            what: "Files that tools downloaded or built for this project. The rest of the project stays as it is.",
            ifRemoved: ifRemoved, changed: newest, parts: parts.sorted { $0.bytes > $1.bytes },
            sharedBytes: shared, unreadable: unreadable, blockedBy: running.use(ofProject: project.root).blockedBy)
        return [.measured(parts.isEmpty || finding.bytes < minimumBytes ? nil : finding)]
    }

    private static func step(_ run: String, in place: String, root: String) -> String {
        "`\(run)`" + (place == root ? "" : " in " + place.dropFirst(root.count + 1))
    }

    /// How to get a folder back. The nearest lock file wins, because a package can have its own.
    private func restoreStep(_ folder: Folder, root: String) -> String? {
        let parent = (folder.path as NSString).deletingLastPathComponent
        var place = parent
        while place == root || place.hasPrefix(root + "/") {
            for step in folder.kind.restore ?? [] {
                if let file = step.file {
                    guard Self.exists(place + "/" + file) else { continue }
                    if let text = step.containing, (try? String(contentsOfFile: place + "/" + file, encoding: .utf8))?.contains(text) != true { continue }
                }
                return Self.step(step.run, in: place, root: root)
            }
            place = (place as NSString).deletingLastPathComponent
        }
        return nil
    }

    static let idPrefix = "project/"

    /// Checks again right before something is put back.
    public func use(of id: Finding.ID, running: Running) -> Use {
        running.use(ofProject: String(id.dropFirst(Self.idPrefix.count)))
    }
}
