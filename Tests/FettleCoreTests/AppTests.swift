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
        AppScanner(home: home.url, applications: home.full("AllApps"), systemApplications: home.full("SystemApps"),
                   systemLibrary: home.full("SystemLibrary"), minimumBytes: 1, lastOpened: { _ in nil }, copies: { _ in [] })
    }

    private func scan(running: Running = Running()) async -> [String: Finding] {
        var found: [String: Finding] = [:]
        for await event in scanner.scan(running: running) {
            if case .measured(let finding?) = event { found[finding.name] = finding }
        }
        return found
    }

    private var scanners: Scanners {
        Scanners(caches: Scanner(home: home.url, rules: []), projects: ProjectScanner(home: home.url, kinds: []), apps: scanner)
    }

    /// Moves it, puts it back, and says what went.
    private func move(_ finding: Finding, withData: Bool = false, _ running: Running = Running()) async -> (went: Set<String>, problems: [Problem]) {
        let cleaner = cleaner()
        let report = await scanners.moveToTrash([finding], withData: withData ? [finding.id] : [], using: cleaner) { running }
        let went = Set(report.cleanup?.items.map { String($0.originalPath.dropFirst(home.path.count + 1)) } ?? [])
        if let cleanup = report.cleanup { expectNoProblems(await cleaner.putBack(cleanup: cleanup.id)) }
        return (went, report.problems)
    }

    private func job(_ name: String, runs program: String) throws {
        try home.file("Library/LaunchAgents/\(name).plist")
        try PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": [program]], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: home.full("Library/LaunchAgents/\(name).plist")))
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
        var found = await scan()
        #expect(found.count == 2 && found.values.allSatisfy { $0.parts.count == 1 && $0.left.count == 1 })

        // Deep inside another folder, or somewhere only macOS knows about.
        try home.file("AllApps/Maker/Suite/x")
        try FileManager.default.moveItem(atPath: home.full("Applications/Notes Old.app"), toPath: home.full("AllApps/Maker/Suite/Notes Old.app"))
        #expect(await scan()["Notes"]?.parts.count == 1)
        try FileManager.default.removeItem(atPath: home.full("AllApps/Maker"))
        #expect(await scan()["Notes"]?.parts.count == 2)
        var elsewhere = scanner
        elsewhere = AppScanner(home: home.url, applications: elsewhere.pathGuard.applications, systemApplications: home.full("SystemApps"), minimumBytes: 1,
                               lastOpened: { _ in nil }, copies: { _ in ["/Volumes/Other/Notes.app"] })
        found = [:]
        for await event in elsewhere.scan(running: Running()) { if case .measured(let finding?) = event { found[finding.name] = finding } }
        #expect(found["Notes"]?.parts.count == 1)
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
        try job("com.example.sync.agent", runs: home.full("AllApps/Sync.app/Contents/MacOS/main"))
        try job("me.nightly", runs: home.full("AllApps/Sync.app/Contents/MacOS/main"))
        try job("com.example.sync.other", runs: "/usr/bin/true")
        let found = try #require(await scan()["Sync"])
        #expect(short(found.parts) == ["AllApps/Sync.app", "Library/Caches/com.example.sync.helper", "Library/LaunchAgents/com.example.sync.agent.plist"])
        #expect(found.left.map(\.path) == [home.full("Library/LaunchAgents/me.nightly.plist")]) // Someone may have written this one.
    }

    @Test func appleAppsCountWhenDecidingWhoseFilesTheyAre() async throws {
        for folder in ["AllApps", "SystemApps"] {
            try app(folder + "/Motion.app", id: "com.apple.motionapp")
            try app("AllApps/Motion Calendar.app", id: "com.example.motion", name: "Motion")
            for file in ["Application Support/Motion/x", "Caches/Motion/x"] { try home.file("Library/" + file) }
            let found = await scan()
            #expect(found.keys.sorted() == ["Motion Calendar"] && found["Motion Calendar"]?.parts.count == 1 && found["Motion Calendar"]?.data.isEmpty == true)
            try FileManager.default.removeItem(atPath: home.full(folder))
        }
    }

    @Test func anAppThatCannotBeReadStillKeepsItsName() async throws {
        try app("AllApps/Chat.app", id: "com.example.chat")
        for file in ["Caches/Chat/a", "Application Support/Chat/a"] { try home.file("Library/" + file) }
        #expect(await scan()["Chat"]?.data.count == 1)
        try app("AllApps/Other/Chat.app", id: "chat") // Not a proper identifier.
        #expect(await scan()["Chat"]?.data.isEmpty == true)
        try FileManager.default.removeItem(atPath: home.full("AllApps/Other"))
        try home.file("AllApps/Other/Chat.app/Wrapper/a") // Like an iPhone app: no details where Fettle looks.
        let found = try #require(await scan()["Chat"])
        #expect(found.parts.count == 1 && found.data.isEmpty)
        try FileManager.default.removeItem(atPath: home.full("AllApps/Other"))
        try FileManager.default.createSymbolicLink(atPath: home.full("AllApps/Alias.app"), withDestinationPath: home.full("AllApps/Chat.app"))
        #expect(await scan()["Chat"]?.data.count == 1) // A link to the same app isn't another app.
    }

    @Test func settingsForThisMacOnlyGoToo() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        let id = "0F9A3C1E-1111-2222-3333-444455556666"
        for name in ["com.example.notes.\(id)", "com.example.notes.helper.\(id)", "com.example.notes.extra", "com.apple.notes.\(id)"] { try home.file("Library/Preferences/ByHost/\(name).plist") }
        #expect(await move(try #require(await scan()["Notes"])).went == ["AllApps/Notes.app", "Library/Preferences/ByHost/com.example.notes.\(id).plist"])
    }

    @Test func theNoteOnlyMentionsWhatHappens() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Caches/com.example.notes/a")
        #expect(await scan()["Notes"]?.ifRemoved.contains("settings") == false)
        try home.file("Library/Preferences/com.example.notes.plist")
        #expect(await scan()["Notes"]?.ifRemoved.contains("settings go too") == true)
        try home.file("AllApps/Notes.app/Contents/SharedSupport/prefix/drive_c/users/me/save.dat")
        #expect(await scan()["Notes"]?.ifRemoved.contains("keeps your files inside itself") == true)
    }

    @Test func aVariantOfAnAppMayShareItsFolder() async throws {
        try app("AllApps/Firefox.app", id: "org.mozilla.firefox")
        try home.file("Library/Application Support/Firefox/profile")
        #expect(await scan()["Firefox"]?.data.count == 1)
        try app("AllApps/Firefox Developer Edition.app", id: "org.mozilla.firefoxdeveloperedition")
        let found = await scan()
        #expect(found.values.allSatisfy { $0.data.isEmpty })
        #expect(found["Firefox"]?.left.map(\.path) == [home.full("Library/Application Support/Firefox")]) // And it says so.
    }

    /// The disk treats these as the same name, so the lists of protected and shared folders have to as well.
    @Test(arguments: [("1Pa\u{17F}\u{17F}word", "1Password"), ("1Pa\u{DF}word", "1Password"), ("Micro\u{17F}oft", "Microsoft"), ("Bitwarden", "Bitwarden")])
    func anOddlySpelledNameGetsNothingExtra(_ name: String, _ folder: String) async throws {
        try app("AllApps/Odd.app", id: "com.example.odd", name: name)
        for file in ["Application Support/\(folder)/vault", "Caches/\(folder)/x"] { try home.file("Library/" + file) }
        let found = try #require(await scan()["Odd"])
        #expect(!found.withData().parts.contains { $0.path.contains("Application Support") || $0.path.contains("Microsoft") })
    }

    @Test func bigSettingsFilesCountAsData() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist", bytes: 2_000_000)
        let found = try #require(await scan()["Notes"])
        #expect(found.parts.count == 1 && short(found.data) == ["Library/Preferences/com.example.notes.plist"])
        // It was shown as data, so it stays data even if it's small by the time it's moved.
        try home.file("Library/Preferences/com.example.notes.plist", bytes: 10)
        #expect(await move(found).went == ["AllApps/Notes.app"])
        #expect(await move(found, withData: true).went.count == 2)
    }

    @Test func appleAppsAndFettleAreNotListed() async throws {
        try app("AllApps/Safari.app", id: "com.apple.Safari")
        try app("AllApps/Fettle.app", id: "io.github.keshav75.fettle")
        try app("AllApps/Broken.app", id: "../../Documents")
        try app("Documents/Hidden.app", id: "com.example.hidden")
        try FileManager.default.createSymbolicLink(atPath: home.full("AllApps/Link.app"), withDestinationPath: home.full("Documents/Hidden.app"))
        #expect(await scan().isEmpty)
    }

    // MARK: What stays

    @Test func saysWhatItLeavesBehind() async throws {
        try app("AllApps/1Password.app", id: "com.1password.1password")
        try home.file("Library/Application Support/1Password/vault")
        try home.file("Library/Containers/com.1password.1password/Data/a")
        try home.file("Library/Group Containers/ABCDE12345.com.1password.1password/x")
        try home.file("Library/Group Containers/ABCDE12345.com.1password.1passwordx/x")
        try home.file("SystemLibrary/LaunchDaemons/com.1password.1password.updater.plist")
        let found = try #require(await scan()["1Password"])
        #expect(found.parts.count == 1 && found.data.isEmpty)
        #expect(found.left.contains { $0.reason.contains("Documents you made") } && !found.left.contains { $0.reason.contains("delete it") })
        #expect(Set(found.left.map { String($0.path.dropFirst(home.path.count + 1)) }) == [
            "Library/Application Support/1Password", "Library/Containers/com.1password.1password",
            "Library/Group Containers/ABCDE12345.com.1password.1password", "SystemLibrary/LaunchDaemons/com.1password.1password.updater.plist"])
    }

    @Test func anOpenAppOrItsHelperBlocksIt() async throws {
        try app("AllApps/Chat.app", id: "com.example.chat")
        for id in ["com.example.CHAT", "com.example.chat.helper"] {
            let running = Running(apps: [.init(name: "Chat", bundleID: id)])
            #expect(await scan(running: running)["Chat"]?.blockedBy == ["Chat"])
            #expect(scanner.use(of: "app/" + home.full("AllApps/Chat.app"), paths: [], running: running).blockedBy == ["Chat"])
        }
        #expect(await scan(running: Running(apps: [.init(name: "Chatty", bundleID: "com.example.chatty")]))["Chat"]?.blockedBy == [])
    }

    @Test(arguments: ["AllApps/Sync.app/Contents/MacOS/main", "Library/Caches/com.example.sync/c", "Library/Application Support/Sync/db"])
    func aBackgroundProgramWithAFileOpenBlocksIt(_ file: String) async throws {
        try app("AllApps/Sync.app", id: "com.example.sync")
        for name in ["Library/Caches/com.example.sync/c", "Library/Application Support/Sync/db"] { try home.file(name) }
        let running = Running(openFiles: [.init(path: home.full(file), program: "syncd")])
        let found = try #require(await scan(running: running)["Sync"])
        #expect(found.blockedBy == ["syncd"] && !found.canBeMoved)
        let result = await move(found, running)
        #expect(result.went.isEmpty && result.problems.count == 1)
        #expect(await scan(running: Running(openFiles: [.init(path: home.full(file) + "/../../Other", program: "x")]))["Sync"]?.canBeMoved != nil)
    }

    // MARK: Checking again

    @Test func anUnchangedAppPassesTheSecondCheck() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        for file in ["Preferences/com.example.notes.plist", "Application Support/Notes/db"] { try home.file("Library/" + file) }
        let found = try #require(await scan()["Notes"])
        for (withData, count) in [(false, 2), (true, 3)] {
            let result = await move(found, withData: withData)
            #expect(result.went.count == count && result.problems.isEmpty)
        }
    }

    @Test func changesAfterTheScanAreRespected() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        let found = try #require(await scan()["Notes"])
        try home.file("Library/Caches/com.example.notes/new") // Wasn't on screen, so it isn't moved.
        #expect(await move(found).went == ["AllApps/Notes.app", "Library/Preferences/com.example.notes.plist"])
        try app("AllApps/Notes 2.app", id: "com.example.notes") // Now the settings are shared.
        let shared = await move(found)
        #expect(shared.went == ["AllApps/Notes.app"] && shared.problems.count == 1)
        try app("AllApps/Notes.app", id: "com.example.notes", ["CFBundleShortVersionString": "2.0"]) // Updated.
        #expect(await move(found).went.isEmpty)
        try app("AllApps/Notes.app", id: "com.other.app")
        #expect(await move(found).went.isEmpty)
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

    /// Like an app that only an administrator can remove.
    private func locked(_ found: Finding) -> Finding {
        Finding(id: found.id, place: .app, name: found.name, consequence: .redownloads, what: "w", ifRemoved: "r",
                parts: found.parts, data: found.data, app: found.app, needsFinder: true)
    }

    @Test func leftoversCanBeClearedAfterFinderRemovesTheApp() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        let found = locked(try #require(await scan()["Notes"]))
        #expect(!found.canBeMoved && scanner.refreshed([found], running: Running()) == [found])
        try FileManager.default.removeItem(atPath: home.full("AllApps/Notes.app"))
        let rest = try #require(scanner.refreshed([found], running: Running()).first)
        #expect(rest.canBeMoved && rest.name == "Notes leftovers" && short(rest.parts) == ["Library/Preferences/com.example.notes.plist"])
        #expect(scanner.refreshed([rest], running: Running()) == [rest])
        #expect(await move(rest).went == ["Library/Preferences/com.example.notes.plist"])
        try app("AllApps/Notes.app", id: "com.example.notes") // Installed again before they were cleared.
        #expect(await move(rest).went.isEmpty)
    }

    @Test func removingOneOfTwoCopiesLeavesTheOtherWithItsSettings() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try app("AllApps/Notes 2.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        let found = await scan()
        #expect(found["Notes"]?.left.map(\.path) == [home.full("AllApps/Notes 2.app")]) // Names the one that stays.
        try FileManager.default.removeItem(atPath: home.full("AllApps/Notes.app"))
        let list = scanner.refreshed([found["Notes"]!, found["Notes 2"]!], running: Running())
        #expect(list.map(\.name) == ["Notes 2"] && list.first?.parts.count == 2)
    }

    @Test func anAppThatOnlyMovedKeepsItsSettings() async throws {
        try app("AllApps/Notes.app", id: "com.example.notes")
        try home.file("Library/Preferences/com.example.notes.plist")
        let found = locked(try #require(await scan()["Notes"]))
        let open = Running(apps: [.init(name: "Notes", bundleID: "com.example.notes")])
        try home.file("AllApps/Work/x")
        try FileManager.default.moveItem(atPath: home.full("AllApps/Notes.app"), toPath: home.full("AllApps/Work/Notes.app"))
        let moved = try #require(scanner.refreshed([found], running: open).first)
        #expect(moved.name == "Notes" && moved.parts.first?.path == home.full("AllApps/Work/Notes.app") && moved.blockedBy == ["Notes"])
        // Moved somewhere Fettle doesn't look, but still open.
        try FileManager.default.moveItem(atPath: home.full("AllApps/Work/Notes.app"), toPath: home.full("Notes.app"))
        #expect(scanner.refreshed([found], running: open).isEmpty)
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
