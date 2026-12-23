import AppKit
import CoreServices
import Foundation

/// What Fettle knows about an app from the app itself.
public struct InstalledApp: Sendable, Hashable {
    let path: String
    let id: String
    let names: Set<String>
    let version: String?
    let isFromAppStore: Bool
    /// Identifiers of helpers inside the app that start with the app's own.
    let helpers: Set<String>

    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var ids: Set<String> { helpers.union([id]) }
    /// Apps that came with the Mac aren't offered, and neither is Fettle.
    var isOffered: Bool { !id.isEmpty && !folded(id).hasPrefix("com.apple.") && !folded(id).hasPrefix("io.github.keshav75.fettle") }
}

/// Finds installed apps and the files each one keeps in your Library.
///
/// Files are matched by the app's exact identifier or exact name, never by something similar. It's better
/// to leave a file behind than to take one that belongs to another app.
public struct AppScanner: Sendable {
    public let pathGuard: PathGuard
    public var minimumBytes: Int64
    let lastOpened: @Sendable (String) -> Date?
    /// Everywhere macOS knows an app with this identifier to be.
    let copies: @Sendable (String) -> [String]
    /// Folders outside home where apps leave parts that only an administrator can remove.
    let systemLibrary: String

    let systemApplications: String

    public init(home: URL, applications: String = "/Applications", systemApplications: String = "/System/Applications",
                systemLibrary: String = "/Library", minimumBytes: Int64 = 5_000_000,
                lastOpened: @escaping @Sendable (String) -> Date? = AppScanner.lastOpened,
                copies: @escaping @Sendable (String) -> [String] = AppScanner.copies) {
        pathGuard = PathGuard(home: home, applications: applications)
        self.systemLibrary = systemLibrary
        self.minimumBytes = minimumBytes
        self.lastOpened = lastOpened
        self.copies = copies
        self.systemApplications = systemApplications
    }

    // MARK: Find

    /// Every app in the usual folders, including ones that aren't offered. Those matter for telling whose files are whose.
    func installed() -> [InstalledApp] {
        [pathGuard.applications, pathGuard.home + "/Applications", systemApplications].flatMap { Self.bundles(in: $0, depth: 4) }
            .map { path in
                // A link stands for the app it leads to.
                guard ProjectScanner.isLink(path), let real = realpath(path, nil) else { return path }
                defer { free(real) }
                return String(cString: real)
            }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            // An app that can't be read isn't offered, but files with its name may well be its own.
            .map { Self.read($0) ?? InstalledApp(path: $0, id: "", names: Self.names($0, Self.info($0) ?? [:]), version: nil, isFromAppStore: false, helpers: []) }
    }

    private static func bundles(in folder: String, depth: Int) -> [String] {
        guard depth > 0 else { return [] }
        return list(folder).flatMap { name in
            name.hasSuffix(".app") ? [folder + "/" + name] : bundles(in: folder + "/" + name, depth: depth - 1)
        }
    }

    private static func list(_ folder: String) -> [String] {
        var info = stat()
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    private static func info(_ bundle: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: bundle + "/Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func read(_ path: String) -> InstalledApp? {
        var file = stat()
        guard lstat(path, &file) == 0, file.st_mode & S_IFMT == S_IFDIR, let info = info(path),
              let id = info["CFBundleIdentifier"] as? String, isPlain(id), id.contains(".") else { return nil }
        let own = folded(id)
        var helpers: Set<String> = []
        for folder in ["Contents/Library/LoginItems", "Contents/Helpers", "Contents/Frameworks", "Contents/PlugIns", "Contents/XPCServices"] {
            for name in list(path + "/" + folder) {
                if let helper = Self.info(path + "/" + folder + "/" + name)?["CFBundleIdentifier"] as? String,
                   isPlain(helper), folded(helper).hasPrefix(own + ".") { helpers.insert(helper) }
            }
        }
        return InstalledApp(path: path, id: id, names: names(path, info),
                   version: info["CFBundleShortVersionString"] as? String,
                   isFromAppStore: ProjectScanner.exists(path + "/Contents/_MASReceipt/receipt"), helpers: helpers)
    }

    private static func names(_ path: String, _ info: [String: Any]) -> Set<String> {
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let names = [fileName, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String].compactMap { $0 }
        return Set(names.filter { isPlain($0) && $0.count > 2 && !sharedNames.contains(folded($0)) })
    }

    /// Safe to use as a single folder name.
    private static func isPlain(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("*")
            && !name.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

    /// Folders with these names hold files from many apps.
    private static let sharedNames: Set<String> = [
        "adobe", "apple", "autodesk", "google", "jetbrains", "microsoft", "mozilla", "electron", "chromium", "java", "helper",
        "updater", "update", "launcher", "installer", "uninstaller", "app", "data", "cache", "caches", "crashreporter", "logs",
        "addressbook", "callhistorydb", "cloudkit", "dock", "knowledge", "mobilesync", "networkserviceproxy", "script editor",
        "syncservices", "stickies", "fileprovider", "icloud", "default", "preferences", "fonts",
    ]

    /// Well-known apps that keep their files in a folder with another name.
    private static let known: [String: (support: [String], caches: [String])] = [
        "com.google.chrome": (["Google/Chrome"], ["Google/Chrome"]),
        "com.brave.browser": (["BraveSoftware/Brave-Browser"], ["BraveSoftware/Brave-Browser"]),
        "com.microsoft.vscode": (["Code"], []),
    ]

    // MARK: Files that belong to an app

    enum Role { case cache, settings, data }

    /// Where to look, relative to `~/Library`. Nothing here has been checked for safety yet.
    func files(of app: InstalledApp, others: [InstalledApp]) -> [(path: String, role: Role)] {
        let library = pathGuard.home + "/Library/"
        let takenIDs = Set(others.flatMap(\.ids).map(folded))
        let ids = app.ids.filter { !takenIDs.contains(folded($0)) }
        let names = app.names.subtracting(sharedNames(app, others: others))
        let known = Self.known[folded(app.id)]

        var paths: [(String, Role)] = []
        for id in ids.sorted() {
            paths += [("Caches/" + id, .cache), ("Caches/" + id + ".ShipIt", .cache), ("Logs/" + id, .cache),
                      ("Saved Application State/" + id + ".savedState", .cache),
                      ("Preferences/" + id + ".plist", .settings), ("HTTPStorages/" + id, .settings),
                      ("HTTPStorages/" + id + ".binarycookies", .settings), ("Cookies/" + id + ".binarycookies", .settings),
                      ("Application Support/" + id, .data), ("WebKit/" + id, .data)]
        }
        // Settings that only apply to this Mac end in its hardware identifier.
        for name in Self.list(library + "Preferences/ByHost") where ids.contains(where: { id in
            let file = folded(name), start = folded(id) + "."
            return file.hasPrefix(start) && file.hasSuffix(".plist") && UUID(uuidString: String(file.dropFirst(start.count).dropLast(6))) != nil
        }) { paths.append(("Preferences/ByHost/" + name, .settings)) }
        for name in names.sorted() {
            paths += [("Caches/" + name, .cache), ("Logs/" + name, .cache), ("Application Support/" + name, .data)]
        }
        paths += (known?.caches ?? []).map { ("Caches/" + $0, .cache) } + (known?.support ?? []).map { ("Application Support/" + $0, .data) }
        paths += jobs(of: app).filter(\.isOwn).map { ("LaunchAgents/" + $0.name, .settings) }

        var seen: Set<String> = []
        return paths.map { (library + $0.0, $0.1) }.filter { ProjectScanner.exists($0.0) && seen.insert(folded($0.0)).inserted }
    }

    /// Names that another app could be using as well. "Firefox Developer Edition" may well keep its files under "Firefox".
    private func sharedNames(_ app: InstalledApp, others: [InstalledApp]) -> Set<String> {
        let taken = others.flatMap(\.names).map(folded)
        return app.names.filter { name in
            let mine = folded(name)
            return taken.contains { $0 == mine || $0.hasPrefix(mine + " ") }
        }
    }

    /// Background jobs that run something inside the app. Only one named after the app is the app's own.
    private func jobs(of app: InstalledApp) -> [(name: String, isOwn: Bool)] {
        let folder = pathGuard.home + "/Library/LaunchAgents"
        return Self.list(folder).filter { launches(folder + "/" + $0, app) }.map { name in
            let label = folded(name)
            return (name, app.ids.contains { label == folded($0) + ".plist" || label.hasPrefix(folded($0) + ".") })
        }
    }

    /// Whether a background job runs something inside the app.
    private func launches(_ path: String, _ app: InstalledApp) -> Bool {
        guard path.hasSuffix(".plist"), let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let job = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let program = job["Program"] as? String ?? (job["ProgramArguments"] as? [String])?.first else { return false }
        return program.hasPrefix(app.path + "/")
    }

    /// Things the app has elsewhere that Fettle can't or won't move, so nobody is told it's all gone.
    private func leftBehind(_ app: InstalledApp) -> [Finding.Left] {
        let library = pathGuard.home + "/Library/"
        let ids = app.ids.map(folded)
        var left: [Finding.Left] = []
        for id in app.ids.sorted() where ProjectScanner.exists(library + "Containers/" + id) {
            left.append(.init(path: library + "Containers/" + id, reason: "The app's private folder, which macOS keeps locked. Documents you made in the app may be in here."))
        }
        for name in Self.list(library + "Group Containers") where ids.contains(where: { ("." + folded(name) + ".").contains("." + $0 + ".") }) {
            left.append(.init(path: library + "Group Containers/" + name, reason: "A private folder the app shares with its helpers, which macOS keeps locked. It may hold things you made."))
        }
        for job in jobs(of: app) where !job.isOwn {
            left.append(.init(path: library + "LaunchAgents/" + job.name, reason: "A background job that opens this app. It isn't named after the app, so you or something else may have made it."))
        }
        for folder in ["LaunchDaemons", "LaunchAgents", "PrivilegedHelperTools", "Application Support"] {
            for name in Self.list(systemLibrary + "/" + folder) {
                let own = folded(name)
                guard own == folded(app.id) || own.hasPrefix(folded(app.id) + ".")
                    || folder == "Application Support" && app.names.contains(where: { folded($0) == own }) else { continue }
                left.append(.init(path: "\(systemLibrary)/\(folder)/\(name)", reason: "This part is shared by everyone on this Mac, so only an administrator can remove it."))
            }
        }
        return left
    }

    // MARK: Scan

    public func scan(running: Running) -> AsyncStream<ScanEvent> {
        ScanEvent.stream({ _ in
            let all = installed()
            return all.filter(\.isOffered).map { app in (app: app, others: all.filter { $0.path != app.path }) }
        }) { [.measured(measure($0.app, others: $0.others, running: running))] }
    }

    private func measure(_ app: InstalledApp, others: [InstalledApp], running: Running) -> Finding? {
        var parts: [Finding.Part] = [], data: [Finding.Part] = [], left = leftBehind(app)
        var needsFinder = false
        do {
            try pathGuard.check(app.path, in: .app)
        } catch .notYours {
            needsFinder = true
        } catch {
            return nil
        }
        guard let size = Sizer.measure(app.path, isCancelled: { Task.isCancelled }) else { return nil }
        parts.append(.init(path: app.path, bytes: size.bytes, note: "The app itself."))

        // Two copies of one app share their files, so those stay as long as the other copy does.
        if let twin = twin(of: app, others: others) {
            left.append(.init(path: twin, reason: "This is another copy of the same app, so its settings and data stay."))
        } else {
            guard let files = measuredFiles(of: app, others: others) else { return nil }
            parts += files.parts
            data = files.data
            left += files.left
        }

        var ifRemoved = app.isFromAppStore ? "You can install it again from the App Store."
            : "To use it again, you'd have to download it from its maker. If you paid for it, make sure you have the licence or your sign-in first."
        if parts.contains(where: { $0.note == Self.settingsNote }) { ifRemoved += " Its settings go too, so it would start fresh and you may have to sign in again." }
        if Self.windowsDrives.contains(where: { ProjectScanner.exists(app.path + "/" + $0) }) {
            ifRemoved += " **This app keeps your files inside itself**, such as saved games or documents, so they go with it. Copy out anything you want first."
        }
        if let cask = Self.cask(app) { ifRemoved += " You installed it with Homebrew, which keeps listing it until you run `brew uninstall --cask --force \(cask)`." }
        let finding = Finding(
            id: Self.idPrefix + app.path, place: .app, name: app.name, consequence: .redownloads,
            what: app.version.map { "An app on your Mac, version \($0)." } ?? "An app on your Mac.", ifRemoved: ifRemoved,
            changed: lastOpened(app.path), parts: parts, data: data, left: left, app: app, needsFinder: needsFinder,
            sharedBytes: size.sharedBytes, blockedBy: use(of: app, paths: (parts + data).map(\.path), running: running).blockedBy)
        // Copies of an app can share their space. Then removing one frees little, but it's still an app someone may want gone.
        return finding.bytes + finding.sharedBytes >= minimumBytes ? finding : nil
    }

    private static let settingsNote = "Settings or sign-ins."

    /// Where Windows apps wrapped as Mac apps keep their files.
    private static let windowsDrives = ["drive_c", "Contents/SharedSupport/prefix/drive_c", "Contents/Resources/drive_c", "Contents/Resources/wineprefix/drive_c"]

    /// Another copy of the same app, wherever it is.
    private func twin(of app: InstalledApp, others: [InstalledApp]) -> String? {
        others.first { folded($0.id) == folded(app.id) }?.path ?? copies(app.id).first { folded($0) != folded(app.path) }
    }

    private func measuredFiles(of app: InstalledApp, others: [InstalledApp]) -> (parts: [Finding.Part], data: [Finding.Part], left: [Finding.Left])? {
        var parts: [Finding.Part] = [], data: [Finding.Part] = []
        let known = files(of: app, others: others)
        var left = sharedNames(app, others: others).sorted().map { pathGuard.home + "/Library/Application Support/" + $0 }
            .filter { path in ProjectScanner.exists(path) && !known.contains { folded($0.path) == folded(path) } }
            .map { Finding.Left(path: $0, reason: "You have another app with a similar name that may use this too, so it stays.") }
        for file in known {
            do {
                try pathGuard.check(file.path, in: .app)
            } catch .protected {
                left.append(.init(path: file.path, reason: "This may hold passwords or keys, so Fettle never touches it."))
                continue
            } catch {
                continue
            }
            guard let size = Sizer.measure(file.path, isCancelled: { Task.isCancelled }) else { return nil }
            switch file.role {
            case .cache: parts.append(.init(path: file.path, bytes: size.bytes, note: "Temporary files or logs."))
            // Some apps keep real content in their settings. Plain settings are tiny.
            case .settings where size.bytes < 1_000_000: parts.append(.init(path: file.path, bytes: size.bytes, note: Self.settingsNote))
            case .settings, .data: data.append(.init(path: file.path, bytes: size.bytes, note: "Things the app saved for you."))
            }
        }
        return (parts, data, left)
    }

    static let idPrefix = "app/"

    /// Homebrew leaves a link to each app it installed.
    private static func cask(_ app: InstalledApp) -> String? {
        for room in ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"] {
            for cask in list(room) {
                for version in list(room + "/" + cask) where
                    (try? FileManager.default.destinationOfSymbolicLink(atPath: "\(room)/\(cask)/\(version)/\(app.name).app")) == app.path { return cask }
            }
        }
        return nil
    }

    /// When Spotlight last saw the app opened. Nil if there's no record.
    public static func lastOpened(_ path: String) -> Date? {
        MDItemCreate(nil, path as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
    }

    /// Every copy macOS has on record that still exists and isn't in the Trash.
    public static func copies(_ id: String) -> [String] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).map(\.path)
            .filter { !$0.contains("/.Trash/") && !$0.contains("/.Trashes/") && ProjectScanner.exists($0) }
    }

    // MARK: Checking again

    private func use(of app: InstalledApp, paths: [String], running: Running) -> Use {
        let ids = app.ids.map(folded)
        let open = running.apps.filter { other in ids.contains { folded(other.bundleID) == $0 || folded(other.bundleID).hasPrefix($0 + ".") } }
        return Use(blockedBy: Set(open.map(\.name)).union(running.programs(using: paths)).sorted())
    }

    public func use(of finding: Finding, running: Running) -> Use {
        let paths = (finding.parts + finding.data).map(\.path)
        return finding.app.map { use(of: $0, paths: paths, running: running) } ?? use(of: finding.id, paths: paths, running: running)
    }

    /// Checks again right before something is put back.
    public func use(of id: Finding.ID, paths: [String], running: Running) -> Use {
        Self.read(String(id.dropFirst(Self.idPrefix.count))).map { use(of: $0, paths: paths, running: running) }
            ?? Use(blockedBy: running.programs(using: paths).sorted())
    }

    /// Looks at the app and everything installed again, right before its files are moved. Nil if they no longer qualify.
    func rechecked(_ finding: Finding, running: Running) -> Finding? {
        guard let app = finding.app else { return nil }
        let all = installed()
        if finding.parts.contains(where: { $0.path == app.path }) {
            guard let now = Self.read(app.path), now == app else { return nil }
            return measure(now, others: all.filter { $0.path != app.path }, running: running)?.agreeing(with: finding)
        }
        guard isGone(app, installed: all, running: running), let files = measuredFiles(of: app, others: all) else { return nil }
        return finding.replacing(parts: files.parts, data: files.data).agreeing(with: finding)
    }

    /// Only true when the app isn't anywhere: moving it to another folder doesn't make its settings leftovers.
    private func isGone(_ app: InstalledApp, installed: [InstalledApp], running: Running) -> Bool {
        !ProjectScanner.exists(app.path) && twin(of: app, others: installed) == nil
            && !running.apps.contains { folded($0.bundleID) == folded(app.id) }
    }

    /// Brings the list up to date when apps on it have gone or come back. If someone dragged one to the Trash, what it left behind can be
    /// cleared here. If they moved it, or have another copy, that one is listed instead.
    public func refreshed(_ findings: [Finding], running: Running) -> [Finding] {
        func mayHaveChanged(_ finding: Finding) -> Bool { finding.app.map { finding.isLeftovers || !ProjectScanner.exists($0.path) } ?? false }
        guard findings.contains(where: mayHaveChanged) else { return findings }
        let all = installed()
        var list: [Finding] = [], updated: [Finding.ID: Finding] = [:]
        for finding in findings {
            guard let app = finding.app, mayHaveChanged(finding) else {
                list.append(finding)
                continue
            }
            if isGone(app, installed: all, running: running) {
                let rest = finding.parts.contains { $0.path == app.path } ? finding.asLeftovers() : finding
                if !rest.parts.isEmpty || !rest.data.isEmpty { list.append(rest) }
            } else if let other = all.first(where: { folded($0.id) == folded(app.id) }),
                      let found = measure(other, others: all.filter { $0.path != other.path }, running: running) {
                updated[found.id] = found
                list.append(found)
            }
        }
        var seen: Set<Finding.ID> = []
        return list.filter { seen.insert($0.id).inserted }.map { updated[$0.id] ?? $0 }
    }
}
