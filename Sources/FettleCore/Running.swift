import AppKit

/// Whether something is being used right now, and by what.
public struct Use: Sendable, Equatable {
    /// Programs that have to be closed before any of it can be moved.
    public var blockedBy: [String] = []
    /// Single folders in a group that are busy, while the rest can still be moved.
    public var busyPaths: [String: [String]] = [:]
    public init(blockedBy: [String] = [], busyPaths: [String: [String]] = [:]) {
        self.blockedBy = blockedBy
        self.busyPaths = busyPaths
    }
}

/// A snapshot of what's open, used to avoid pulling a cache out from under a running program.
public struct Running: Sendable {
    public struct App: Sendable, Equatable {
        public let name: String
        public let bundleID: String
        public init(name: String, bundleID: String) {
            self.name = name
            self.bundleID = bundleID
        }
    }

    public struct OpenFile: Sendable, Hashable {
        public let path: String
        public let program: String
        public init(path: String, program: String) {
            self.path = path
            self.program = program
        }
    }

    public var apps: [App]
    public var processes: Set<String>
    public var openFiles: Set<OpenFile>
    /// The folder each program was started in, such as a project whose server is running.
    public var workingFolders: Set<OpenFile>

    public init(apps: [App] = [], processes: Set<String> = [], openFiles: Set<OpenFile> = [], workingFolders: Set<OpenFile> = []) {
        self.apps = apps
        self.processes = processes
        self.openFiles = openFiles
        self.workingFolders = workingFolders
    }

    @MainActor public static func now() async -> Running {
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> App? in
            guard let id = app.bundleIdentifier else { return nil }
            return App(name: app.localizedName ?? id, bundleID: id)
        }
        return await Task.detached(priority: .userInitiated) {
            var running = programs(filesUnder: NSHomeDirectory() + "/")
            running.apps = apps
            return running
        }.value
    }

    /// Looks at the named apps, and at which programs actually have files open there.
    func use(of rule: Rule, folder: String?, paths: [String]) -> Use {
        var names = Set((rule.processes ?? []).filter(processes.contains))
        for app in apps {
            let named = (rule.apps ?? []).contains { Glob.matches(app.bundleID, $0) }
            let owns = rule.perMatch == true && folder.map {
                app.bundleID.caseInsensitiveCompare($0) == .orderedSame
                    || app.name.caseInsensitiveCompare($0) == .orderedSame
            } == true
            if named || owns { names.insert(app.name) }
        }

        var busy: [String: [String]] = [:]
        for path in paths {
            let folder = path.lowercased()
            let programs = openFiles.filter {
                let file = $0.path.lowercased()
                return file == folder || file.hasPrefix(folder + "/")
            }
            if !programs.isEmpty { busy[path] = Set(programs.map(\.program)).sorted() }
        }
        // In a group of unrelated folders, such as logs, one busy folder doesn't hold up the others.
        if rule.isLooseGroup, busy.count < paths.count { return Use(blockedBy: names.sorted(), busyPaths: busy) }
        return Use(blockedBy: names.union(busy.values.joined()).sorted())
    }

    /// Programs with a file open in any of these.
    func programs(using paths: [String]) -> Set<String> {
        let folders = paths.map { $0.lowercased() + "/" }
        return Set(openFiles.filter { file in
            let file = file.path.lowercased() + "/"
            return folders.contains { file.hasPrefix($0) }
        }.map(\.program))
    }

    /// Which programs are working in a project. A terminal that's only sitting in the folder doesn't count.
    func use(ofProject root: String) -> Use {
        let inside = root.lowercased() + "/"
        let programs = openFiles.union(workingFolders.filter { !Self.shells.contains($0.program) })
            .filter { ($0.path.lowercased() + "/").hasPrefix(inside) }
        return Use(blockedBy: Set(programs.map(\.program)).sorted())
    }

    private static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "login", "tmux", "screen", "nu"]

    /// Programs that only look at files in passing.
    private static let onlookers: Set<String> = ["mds", "mds_stores", "mdworker", "mdworker_shared", "Finder", "fseventsd"]

    private static func programs(filesUnder home: String) -> Running {
        var ids = [pid_t](repeating: 0, count: 16_384)
        let size = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &ids, Int32(ids.count * MemoryLayout<pid_t>.stride))
        func isWatched(_ path: String) -> Bool { path.hasPrefix(home) || path.hasPrefix("/Applications/") }
        var names: Set<String> = []
        var files: Set<OpenFile> = []
        var folders: Set<OpenFile> = []
        for id in ids.prefix(max(Int(size), 0) / MemoryLayout<pid_t>.stride) where id != getpid() {
            guard let name = text(256, { proc_name(id, $0, 256) }) else { continue }
            names.insert(name)
            // A program can also be running from inside a cache folder.
            if let program = text(4096, { proc_pidpath(id, $0, 4096) }), isWatched(program) {
                files.insert(OpenFile(path: program, program: appName(id) ?? name))
            }
            var paths = proc_vnodepathinfo()
            if proc_pidinfo(id, PROC_PIDVNODEPATHINFO, 0, &paths, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 {
                let folder = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) {
                    String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
                }
                if folder.hasPrefix(home) { folders.insert(OpenFile(path: folder, program: appName(id) ?? name)) }
            }
            let bytes = proc_pidinfo(id, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0, !onlookers.contains(name) else { continue }
            var open = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.stride)
            let used = proc_pidinfo(id, PROC_PIDLISTFDS, 0, &open, bytes)
            var program: String?
            for file in open.prefix(max(Int(used), 0) / MemoryLayout<proc_fdinfo>.stride)
            where file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfowithpath()
                guard proc_pidfdinfo(id, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info,
                                     Int32(MemoryLayout<vnode_fdinfowithpath>.size)) > 0 else { continue }
                let path = withUnsafeBytes(of: &info.pvip.vip_path) {
                    String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
                }
                guard isWatched(path) else { continue }
                if program == nil { program = appName(id) ?? name }
                files.insert(OpenFile(path: path, program: program!))
            }
        }
        return Running(processes: names, openFiles: files, workingFolders: folders)
    }

    /// "Google Chrome" for any of Chrome's many helper processes.
    private static func appName(_ id: pid_t) -> String? {
        text(4096) { proc_pidpath(id, $0, 4096) }?.split(separator: "/").first { $0.hasSuffix(".app") }
            .map { String($0.dropLast(4)) }
    }

    private static func text(_ size: Int, _ fill: (UnsafeMutablePointer<CChar>) -> Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: size)
        return buffer.withUnsafeMutableBufferPointer { fill($0.baseAddress!) > 0 ? String(cString: $0.baseAddress!) : nil }
    }
}

/// Turns a folder name such as `com.linear` into something readable.
public enum AppNames {
    public static func readable(_ folder: String) -> String {
        if folder.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: folder) {
            return url.deletingPathExtension().lastPathComponent
        }
        return folder
    }
}
