import Foundation
import Testing
@testable import FettleCore

@Suite struct AppTests {
    let home: FakeHome
    init() throws { home = try FakeHome() }

    private func app(_ path: String, id: String, name: String? = nil, _ extra: [String: Any] = [:]) throws {
        try home.file(path + "/Contents/MacOS/main")
        var info: [String: Any] = ["CFBundleIdentifier": id]
        if let name { info["CFBundleName"] = name }
        info.merge(extra) { $1 }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: home.full(path + "/Contents/Info.plist")))
    }

    private var scanner: AppScanner {
        AppScanner(home: home.url, applications: home.full("AllApps"), systemLibrary: home.full("SystemLibrary"), minimumBytes: 1,
                   lastOpened: { _ in nil })
    }

    private func scan(running: Running = Running()) async -> [String: Finding] {
        var found: [String: Finding] = [:]
        for await event in scanner.scan(running: running) {
            if case .measured(let finding?) = event { found[finding.name] = finding }
        }
        return found
    }

    private func cleaner() -> Cleaner {
        Cleaner(home: home.url, applications: home.full("AllApps"),
                trashCan: FakeTrash(folder: home.full(".Trash"), returned: home.full(".Trash"), afterTrashing: { _ in }), historyFile: home.historyFile)
    }

    private func short(_ parts: [Finding.Part]) -> Set<String> { Set(parts.map { String($0.path.dropFirst(home.path.count + 1)) }) }

    // MARK: Matching

    @Test func findsAnAppsFilesAndKeepsItsDataSeparate() async throws {
        try app("AllApps/Notes Plus.app", id: "com.example.notes", name: "NotesPlus")
        for file in ["Caches/com.example.notes/a", "Preferences/com.example.notes.plist", "Logs/Notes Plus/a", "Application Support/NotesPlus/db",
                     "Saved Application State/com.example.notes.savedState/a", "WebKit/com.example.notes/a"] { try home.file("Library/" + file) }
        let found = try #require(await scan()["Notes Plus"])
        #expect(short(found.parts) == ["AllApps/Notes Plus.app", "Library/Caches/com.example.notes", "Library/Preferences/com.example.notes.plist",
                                       "Library/Logs/Notes Plus", "Library/Saved Application State/com.example.notes.savedState"])
        #expect(short(found.data) == ["Library/Application Support/NotesPlus", "Library/WebKit/com.example.notes"])
        #expect(found.parts.first?.path == home.full("AllApps/Notes Plus.app") && found.canBeMoved)
    }

    @Test(arguments: [
        "Preferences/com.example.notes2.plist", "Preferences/com.example.notes.beta.plist", "Application Support/Notes",
        "Application Support/Notes Plus Pro", "Caches/com.example", "Containers/com.example.notes/Data", "Application Support/Example/Notes Plus",
    ])
    func similarNamesAreNotEnough(_ file: String) async throws {
        try app("AllApps/Notes Plus.app", id: "com.example.notes")
        try home.file("Library/" + file + "/a")
        let found = try #require(await scan()["Notes Plus"])
        #expect(found.parts.count == 1 && found.data.isEmpty)
    }

    @Test func filesThatCouldBelongToAnotherAppStay() async throws {
        try app("AllApps/Chat.app", id: "com.one.chat")
        try app("AllApps/Other/Chat Two.app", id: "com.two.chat", name: "Chat")
        try home.file("Library/Application Support/Chat/a")
        let found = await scan()
        #expect(found.count == 2 && found.values.allSatisfy { $0.data.isEmpty })
    }

    @Test func aSecondCopyKeepsTheSharedSettings() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try app("Applications/Notes Old.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        let found = await scan()
        #expect(found.count == 2 && found.values.allSatisfy { $0.parts.count == 1 && $0.left.count == 1 })
    }

    @Test func foldersSharedByManyAppsAreNeverMatched() async throws {
        try app("AllApps/Google.app", id: "com.google.thing", name: "Google")
        try app("AllApps/Google Chrome.app", id: "com.google.Chrome", name: "Chrome")
        for file in ["Application Support/Google/Chrome/a", "Application Support/Google/Other/a", "Caches/Google/Chrome/a"] { try home.file("Library/" + file) }
        let found = await scan()
        #expect(found["Google"]?.data.isEmpty == true)
        #expect(short(found["Google Chrome"]!.data) == ["Library/Application Support/Google/Chrome"])
        #expect(short(found["Google Chrome"]!.parts).contains("Library/Caches/Google/Chrome"))
    }

    @Test func helpersInsideTheAppCountButSharedPartsDoNot() async throws {
        try app("AllApps/Sync.app", id: "com.example.sync")
        try app("AllApps/Sync.app/Contents/Library/LoginItems/Helper.app", id: "com.example.sync.helper")
        try app("AllApps/Sync.app/Contents/Frameworks/Sparkle.framework", id: "org.sparkle-project.Sparkle")
        for id in ["com.example.sync.helper", "org.sparkle-project.Sparkle"] { try home.file("Library/Caches/\(id)/a") }
        for (name, program) in [("job", home.full("AllApps/Sync.app/Contents/MacOS/main")), ("other", "/usr/bin/true")] {
            try home.file("Library/LaunchAgents/\(name).plist")
            try PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": [program]], format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: home.full("Library/LaunchAgents/\(name).plist")))
        }
        #expect(short(try #require(await scan()["Sync"]).parts)
            == ["AllApps/Sync.app", "Library/Caches/com.example.sync.helper", "Library/LaunchAgents/job.plist"])
    }

    @Test func appleAppsAndFettleAreNotListed() async throws {
        try app("AllApps/Safari.app", id: "com.apple.Safari")
        try app("AllApps/Fettle.app", id: "io.github.keshav75.fettle")
        try app("AllApps/Broken.app", id: "../../Documents")
        try FileManager.default.createSymbolicLink(atPath: home.full("AllApps/Link.app"), withDestinationPath: home.full("AllApps/Safari.app"))
        #expect(await scan().isEmpty)
    }

    // MARK: What stays

    @Test func saysWhatItLeavesBehind() async throws {
        try app("AllApps/1Password.app", id: "com.1password.1password")
        try home.file("Library/Application Support/1Password/vault")
        try home.file("Library/Containers/com.1password.1password/Data/a")
        try home.file("SystemLibrary/LaunchDaemons/com.1password.1password.updater.plist")
        let found = try #require(await scan()["1Password"])
        #expect(found.parts.count == 1 && found.data.isEmpty)
        #expect(Set(found.left.map { String($0.path.dropFirst(home.path.count + 1)) }) == [
            "Library/Application Support/1Password", "Library/Containers/com.1password.1password",
            "SystemLibrary/LaunchDaemons/com.1password.1password.updater.plist"])
    }

    @Test func anOpenAppOrItsHelperBlocksIt() async throws {
        try app("AllApps/Chat.app", id: "com.example.chat")
        for id in ["com.example.CHAT", "com.example.chat.helper"] {
            let running = Running(apps: [.init(name: "Chat", bundleID: id)])
            #expect(await scan(running: running)["Chat"]?.blockedBy == ["Chat"])
            #expect(scanner.use(of: "app/" + home.full("AllApps/Chat.app"), running: running).blockedBy == ["Chat"])
        }
        #expect(await scan(running: Running(apps: [.init(name: "Chatty", bundleID: "com.example.chatty")]))["Chat"]?.blockedBy == [])
    }

    // MARK: Moving

    @Test func dataStaysUnlessAskedForAndEverythingComesBack() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        try home.file("Library/Application Support/Notes/db")
        let found = try #require(await scan()["Notes"])
        let cleaner = cleaner()
        let first = try #require(await cleaner.moveToTrash([found]).cleanup)
        #expect(!home.exists("AllApps/Notes.app") && !home.exists("Library/Preferences/com.example.notes.plist"))
        #expect(home.exists("Library/Application Support/Notes/db"))
        #expect(await cleaner.putBack(cleanup: first.id).problems.isEmpty)
        #expect(home.exists("AllApps/Notes.app/Contents/Info.plist") && home.exists("Library/Preferences/com.example.notes.plist"))

        let second = try #require(await cleaner.moveToTrash([found.withData()]).cleanup)
        #expect(!home.exists("Library/Application Support/Notes"))
        #expect(await cleaner.putBack(cleanup: second.id).problems.isEmpty)
        #expect(home.exists("Library/Application Support/Notes/db"))
    }

    @Test func settingsStayIfTheAppCannotBeMoved() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        let found = try #require(await scan()["Notes"])
        chmod(home.full("AllApps"), 0o555)
        defer { chmod(home.full("AllApps"), 0o755) }
        let report = await cleaner().moveToTrash([found])
        #expect(report.cleanup == nil && report.problems.count == 1)
        #expect(report.problems[0].reason.contains("Finder"))
        #expect(home.exists("Library/Preferences/com.example.notes.plist"))
    }

    @Test func leftoversCanBeClearedAfterFinderRemovesTheApp() throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        let path = home.full("AllApps/Notes.app")
        let found = Finding(id: "app/" + path, place: .app, name: "Notes", consequence: .redownloads, what: "w", ifRemoved: "r",
                            parts: [.init(path: path, bytes: 1), .init(path: "/x", bytes: 1)], needsFinder: true)
        #expect(!found.canBeMoved && scanner.refreshed(found) == found)
        try FileManager.default.removeItem(atPath: path)
        let rest = try #require(scanner.refreshed(found))
        #expect(rest.canBeMoved && rest.name == "Notes leftovers" && rest.parts.map(\.path) == ["/x"])
    }

    @Test(arguments: ["Documents/a", "Library", "Library/Preferences", "Library/Application Support/Google", "Library/Application Support/x/y",
                      "Library/Keychains/x", "Library/Containers/x", "Library/Mail/x", "Library/Preferences/com.apple.dock.plist",
                      "Library/Application Support/Bitwarden", "AllApps/x", "AllApps/a/b/x.app", "AllApps/x.app/Contents/y.app"])
    func theGuardRefusesEverythingElse(_ path: String) throws {
        try home.file(path + "/a")
        let pathGuard = PathGuard(home: home.url, applications: home.full("AllApps"))
        #expect(throws: PathGuard.Refusal.self) { try pathGuard.check(home.full(path), in: .app) }
    }

    @Test func eachPlaceKeepsToItsOwnList() throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        let pathGuard = PathGuard(home: home.url, applications: home.full("AllApps"))
        for path in ["AllApps/Notes.app", "Library/Preferences/com.example.notes.plist"] {
            #expect(throws: Never.self) { try pathGuard.check(home.full(path), in: .app) }
            #expect(throws: PathGuard.Refusal.self) { try pathGuard.check(home.full(path), in: .cache) }
            #expect(throws: PathGuard.Refusal.self) { try pathGuard.check(home.full(path), in: .project) }
        }
    }
}
