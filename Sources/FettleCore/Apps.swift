import CoreServices
import Foundation

/// Finds installed apps and the files each one keeps in your Library.
///
/// Files are matched by the app's exact identifier or exact name, never by something similar. It's better
/// to leave a file behind than to take one that belongs to another app.
public struct AppScanner: Sendable {
    public let pathGuard: PathGuard
    public var minimumBytes: Int64
    let lastOpened: @Sendable (String) -> Date?
    /// Folders outside home where apps leave parts that only an administrator can remove.
    let systemLibrary: String

    public init(home: URL, applications: String = "/Applications", systemLibrary: String = "/Library", minimumBytes: Int64 = 5_000_000,
                lastOpened: @escaping @Sendable (String) -> Date? = AppScanner.lastOpened) {
        pathGuard = PathGuard(home: home, applications: applications)
        self.systemLibrary = systemLibrary
        self.minimumBytes = minimumBytes
        self.lastOpened = lastOpened
    }

    struct App: Sendable {
        let path: String
        let id: String
        let names: Set<String>
        let version: String?
        let isFromAppStore: Bool
        /// Identifiers of helpers inside the app that start with the app's own.
        let helpers: Set<String>

        var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
        var ids: Set<String> { helpers.union([id]) }
    }

    // MARK: Find

    func apps() -> [App] {
        var found: [App] = []
        for folder in [pathGuard.applications, pathGuard.home + "/Applications"] {
            for name in Self.list(folder) {
                let path = folder + "/" + name
                if name.hasSuffix(".app") {
                    if let app = Self.read(path) { found.append(app) }
                } else {
                    found += Self.list(path).filter { $0.hasSuffix(".app") }.compactMap { Self.read(path + "/" + $0) }
                }
            }
        }
        return found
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

    static func read(_ path: String) -> App? {
        var file = stat()
        guard lstat(path, &file) == 0, file.st_mode & S_IFMT == S_IFDIR, let info = info(path),
              let id = info["CFBundleIdentifier"] as? String, isPlain(id), id.contains(".") else { return nil }
        let own = id.lowercased()
        guard !own.hasPrefix("com.apple."), !own.hasPrefix("io.github.keshav75.fettle") else { return nil }

        var helpers: Set<String> = []
        for folder in ["Contents/Library/LoginItems", "Contents/Helpers", "Contents/Frameworks", "Contents/PlugIns", "Contents/XPCServices"] {
            for name in list(path + "/" + folder) {
                if let helper = Self.info(path + "/" + folder + "/" + name)?["CFBundleIdentifier"] as? String,
                   isPlain(helper), helper.lowercased().hasPrefix(own + ".") { helpers.insert(helper) }
            }
        }
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let names = [fileName, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String].compactMap { $0 }
        return App(path: path, id: id, names: Set(names.filter { isPlain($0) && $0.count > 2 && !sharedNames.contains($0.lowercased()) }),
                   version: info["CFBundleShortVersionString"] as? String,
                   isFromAppStore: ProjectScanner.exists(path + "/Contents/_MASReceipt/receipt"), helpers: helpers)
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
    func files(of app: App, others: [App]) -> [(path: String, role: Role)] {
        let library = pathGuard.home + "/Library/"
        let takenIDs = Set(others.flatMap(\.ids).map { $0.lowercased() })
        let takenNames = Set(others.flatMap(\.names).map { $0.lowercased() })
        let ids = app.ids.filter { !takenIDs.contains($0.lowercased()) }
        let names = app.names.filter { !takenNames.contains($0.lowercased()) }
        let known = Self.known[app.id.lowercased()]

        var paths: [(String, Role)] = []
        for id in ids.sorted() {
            paths += [("Caches/" + id, .cache), ("Caches/" + id + ".ShipIt", .cache), ("Logs/" + id, .cache),
                      ("Saved Application State/" + id + ".savedState", .cache),
                      ("Preferences/" + id + ".plist", .settings), ("HTTPStorages/" + id, .settings),
                      ("HTTPStorages/" + id + ".binarycookies", .settings), ("Cookies/" + id + ".binarycookies", .settings),
                      ("Application Support/" + id, .data), ("WebKit/" + id, .data)]
        }
        for name in names.sorted() {
            paths += [("Caches/" + name, .cache), ("Logs/" + name, .cache), ("Application Support/" + name, .data)]
        }
        paths += (known?.caches ?? []).map { ("Caches/" + $0, .cache) } + (known?.support ?? []).map { ("Application Support/" + $0, .data) }
        for name in Self.list(library + "LaunchAgents") where launches(library + "LaunchAgents/" + name, app) {
            paths.append(("LaunchAgents/" + name, .settings))
        }

        var seen: Set<String> = []
        return paths.map { (library + $0.0, $0.1) }.filter { ProjectScanner.exists($0.0) && seen.insert($0.0.lowercased()).inserted }
    }

    /// Whether a background job runs something inside the app.
    private func launches(_ path: String, _ app: App) -> Bool {
        guard path.hasSuffix(".plist"), let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let job = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let program = job["Program"] as? String ?? (job["ProgramArguments"] as? [String])?.first else { return false }
        return program.hasPrefix(app.path + "/")
    }

    /// Things the app has elsewhere that Fettle can't or won't move, so nobody is told it's all gone.
    private func leftBehind(_ app: App) -> [Finding.Left] {
        var left: [Finding.Left] = []
        let containers = pathGuard.home + "/Library/Containers/"
        for id in app.ids.sorted() where ProjectScanner.exists(containers + id) {
            left.append(.init(path: containers + id, reason: "macOS keeps this app's private folder locked, so Fettle can't move it. You can delete it in Finder."))
            break
        }
        let system = ["LaunchDaemons", "LaunchAgents", "PrivilegedHelperTools", "Application Support"].flatMap { folder in
            Self.list(systemLibrary + "/" + folder).filter { name in
                let name = name.lowercased(), id = app.id.lowercased()
                return name == id || name.hasPrefix(id + ".") || folder == "Application Support" && app.names.contains { $0.lowercased() == name }
            }.map { systemLibrary + "/" + folder + "/" + $0 }
        }
        left += system.map { .init(path: $0, reason: "This part is shared by everyone on this Mac, so only an administrator can remove it.") }
        return left
    }

    // MARK: Scan

    public func scan(running: Running) -> AsyncStream<ScanEvent> {
        ScanEvent.stream({ _ in
            let all = apps()
            return all.map { app in (app: app, others: all.filter { $0.path != app.path }) }
        }) { measure($0.app, others: $0.others, running: running) }
    }

    private func measure(_ app: App, others: [App], running: Running) -> Finding? {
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
        let hasTwin = others.contains { $0.id.caseInsensitiveCompare(app.id) == .orderedSame }
        for file in hasTwin ? [] : files(of: app, others: others) {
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
            case .settings: parts.append(.init(path: file.path, bytes: size.bytes, note: "Settings or sign-ins."))
            case .data: data.append(.init(path: file.path, bytes: size.bytes, note: "Things the app saved for you."))
            }
        }
        if hasTwin { left.append(.init(path: app.path, reason: "You have another copy of this app, so its settings and data stay.")) }

        var ifRemoved = app.isFromAppStore ? "You can install it again from the App Store."
            : "To use it again, you'd have to download it from its maker. If you paid for it, make sure you have the licence or your sign-in first."
        if parts.count > 1 { ifRemoved += " Its settings go too, so it would start fresh." }
        if let cask = Self.cask(app) { ifRemoved += " You installed it with Homebrew, which keeps listing it until you run `brew uninstall --cask --force \(cask)`." }
        let finding = Finding(
            id: Self.idPrefix + app.path, place: .app, name: app.name, consequence: .redownloads,
            what: app.version.map { "An app on your Mac, version \($0)." } ?? "An app on your Mac.", ifRemoved: ifRemoved,
            changed: lastOpened(app.path), parts: parts, data: data, left: left, needsFinder: needsFinder,
            blockedBy: use(of: app, running: running).blockedBy)
        return finding.bytes >= minimumBytes ? finding : nil
    }

    static let idPrefix = "app/"

    /// Homebrew leaves a link to each app it installed.
    private static func cask(_ app: App) -> String? {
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

    // MARK: Checking again

    private func use(of app: App, running: Running) -> Use {
        let ids = Set(app.ids.map { $0.lowercased() })
        let open = running.apps.filter { ids.contains($0.bundleID.lowercased()) || $0.bundleID.lowercased().hasPrefix(app.id.lowercased() + ".") }
        return Use(blockedBy: Set(open.map(\.name)).sorted())
    }

    /// Checks again right before something is moved.
    public func use(of id: Finding.ID, running: Running) -> Use {
        Self.read(String(id.dropFirst(Self.idPrefix.count))).map { use(of: $0, running: running) } ?? Use()
    }

    /// Once someone has dragged an app to the Trash in Finder, what it left behind can be cleared here.
    public func refreshed(_ finding: Finding) -> Finding? {
        guard finding.needsFinder, let app = finding.parts.first, !ProjectScanner.exists(app.path) else { return finding }
        return finding.leftovers()
    }
}
