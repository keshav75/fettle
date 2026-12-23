import Foundation

/// What sort of place something is in. Each has its own list of what may be touched.
public enum Place: String, Codable, Sendable {
    case cache, project, app
}

/// The last word on whether Fettle may touch a path.
///
/// The allowed places live here in code, not in `rules.json`, so a mistaken rule can never
/// reach personal files. Anything not explicitly allowed is refused.
public struct PathGuard: Sendable {
    public enum Refusal: Error, Equatable, Sendable {
        case malformed, outsideAllowedPlaces, protected, link, notYours, otherVolume, missing
    }

    public let home: String
    /// The folder everyone's apps are in.
    public let applications: String
    private let homeDevice: dev_t

    public init(home: URL, applications: String = "/Applications") {
        self.applications = applications
        let resolved = realpath(home.path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? home.path
        self.home = resolved
        var info = stat()
        homeDevice = lstat(resolved, &info) == 0 ? info.st_dev : -1
    }

    // MARK: Allowed places, relative to home

    /// Only things inside these folders, never the folders themselves.
    private static let inside = [
        "Library/Caches", "Library/Logs", ".cache", "Library/Developer/Xcode/iOS DeviceSupport",
    ]

    /// These folders as a whole, or anything inside them.
    private static let atOrInside = [
        "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator/Caches",
        "Library/pnpm/store", ".npm/_cacache", ".yarn/berry/cache", ".bun/install/cache",
        ".gradle/caches", ".gradle/wrapper/dists", ".cargo/registry/cache", ".cargo/registry/src",
        "go/pkg/mod",
    ]

    /// `Library/Application Support/<app>/<one of these>`: Chromium's own cache folder names.
    private static let appSupportCaches: Set<String> = [
        "cache", "code cache", "gpucache", "cacheddata", "cachedextensionvsixs",
        "dawngraphitecache", "dawnwebgpucache",
    ]

    /// Folders inside a project that tools fill by themselves.
    static let projectFolders: Set<String> = [
        "node_modules", ".next", ".nuxt", ".svelte-kit", ".angular", ".turbo", ".parcel-cache", ".venv", "venv",
        "target", "build", ".gradle", "pods", ".build", ".dart_tool",
    ]

    /// Folders in home that don't hold projects.
    static let notProjects: Set<String> = ["library", "applications", "movies", "music", "pictures", "public"]

    /// Folders that look like one file in Finder. Nothing inside them is a project.
    static func isPackage(_ name: String) -> Bool {
        ["app", "appex", "bundle", "framework", "photoslibrary", "xcarchive", "sparsebundle"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    // MARK: Never touched, wherever they appear

    private static let protected = ["*.photoslibrary", "com.apple.*"]

    /// Password managers, sign-in codes and crypto wallets. Compared with spaces and punctuation removed,
    /// so "Proton Pass" and "proton-pass" are both caught. Refusing an unrelated app by accident is fine.
    private static let secrets = [
        "keychain", "1password", "agilebits", "bitwarden", "lastpass", "dashlane", "keepass", "protonpass", "enpass",
        "nordpass", "keeper", "roboform", "strongbox", "authy", "authenticator", "yubi", "gnupg", "secret", "cloudkit",
        "password", "keypass", "passbolt", "psono", "padloc", "buttercup", "vault", "2fas", "enteauth",
        "wallet", "exodus", "ledger", "electrum", "metamask", "trezor", "bitcoin", "monero", "phantom", "sparrow",
    ]
    private static let appleExceptions = ["com.apple.dt.*", "com.apple.python"]

    // MARK: Checks

    /// Full check for something that is about to be measured or moved.
    public func check(_ path: String, in place: Place = .cache) throws(Refusal) {
        try checkPlace(path, in: place)
        var info = stat()
        guard lstat(path, &info) == 0 else { throw .missing }
        guard info.st_uid == getuid() else { throw .notYours }
        guard info.st_dev == homeDevice else { throw .otherVolume }
    }

    /// Checks the location only, so it also works for a path that doesn't exist right now (undo).
    public func checkPlace(_ path: String, in place: Place = .cache) throws(Refusal) {
        guard path.hasPrefix("/"), !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
        else { throw .malformed }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw .malformed }
        if place == .app, isApp(path) { return try checkLinks(path) }
        guard path.hasPrefix(home + "/") else { throw .outsideAllowedPlaces }

        let relative = folded(String(path.dropFirst(home.count + 1)))
        switch place {
        case .cache:
            guard Self.isAllowed(relative) else { throw .outsideAllowedPlaces }
            try Self.checkNames(relative)
        case .project:
            guard Self.isProjectFolder(relative) else { throw .outsideAllowedPlaces }
        case .app:
            guard Self.isAppFile(relative) else { throw .outsideAllowedPlaces }
            try Self.checkNames(relative)
        }
        try checkLinks(path)
    }

    /// Refuses anything reached through a link, so a safe-looking path can't lead somewhere else.
    private func checkLinks(_ path: String) throws(Refusal) {
        let start = path.hasPrefix(home + "/") ? home : applications
        var current = start
        for name in path.dropFirst(start.count + 1).split(separator: "/") {
            current += "/" + name
            var info = stat()
            guard lstat(current, &info) == 0 else { break }
            if info.st_mode & S_IFMT == S_IFLNK { throw .link }
        }
    }

    /// An app in one of the two Applications folders, or one folder further in.
    private func isApp(_ path: String) -> Bool {
        for folder in [applications, home + "/Applications"] where path.hasPrefix(folder + "/") {
            let parts = path.dropFirst(folder.count + 1).split(separator: "/")
            return (1...2).contains(parts.count) && parts.last!.hasSuffix(".app") && !parts.dropLast().contains { $0.hasSuffix(".app") }
        }
        return false
    }

    /// Places in Library where an app keeps its own files, each in something named after the app.
    private static let appFolders: Set<String> = [
        "application support", "caches", "logs", "preferences", "httpstorages", "webkit", "cookies", "launchagents",
        "saved application state",
    ]
    /// Shared folders with one folder per app inside.
    private static let makers: Set<String> = ["google", "bravesoftware"]

    private static func isAppFile(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "library", appFolders.contains(parts[1]) else { return false }
        let isShared = makers.contains(parts[2]) || parts[1] == "preferences" && parts[2] == "byhost"
        return isShared ? parts.count == 4 : parts.count == 3
    }

    private static func checkNames(_ relative: String) throws(Refusal) {
        for name in relative.split(separator: "/").map(String.init) {
            if Self.appleExceptions.contains(where: { Glob.matches(name, $0) }) { continue }
            if Self.protected.contains(where: { Glob.matches(name, $0) }) { throw .protected }
            let letters = name.filter { $0.isLetter || $0.isNumber }
            if Self.secrets.contains(where: letters.contains) { throw .protected }
        }
    }

    /// Only a folder with one of the known names, directly in someone's project. Never one inside another,
    /// in a hidden folder, or in an app.
    private static func isProjectFolder(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count >= 2, projectFolders.contains(parts.last!), !notProjects.contains(parts[0]),
              !relative.hasPrefix("go/pkg/") else { return false }
        return !parts.dropLast().contains { $0.hasPrefix(".") || $0 == "node_modules" || isPackage($0) }
    }

    private static func isAllowed(_ relative: String) -> Bool {
        if inside.contains(where: { relative.hasPrefix($0.lowercased() + "/") }) { return true }
        if atOrInside.contains(where: { relative == $0.lowercased() || relative.hasPrefix($0.lowercased() + "/") }) {
            return true
        }
        let parts = relative.split(separator: "/").map(String.init)
        return parts.count == 4 && parts[0] == "library" && parts[1] == "application support"
            && appSupportCaches.contains(parts[3])
    }
}
