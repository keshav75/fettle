import Foundation
import Testing
@testable import Fettle
@testable import FettleCore

/// The list on screen after things are moved and put back.
@MainActor @Suite struct BoardTests {
    let app = InstalledApp(path: "/A/Notes.app", id: "com.example.notes", names: ["Notes"], version: nil, isFromAppStore: false, helpers: [])
    let board = Board(.app)

    init() {
        board.findings = [Finding(id: "app/Notes", place: .app, name: "Notes", consequence: .redownloads, what: "w", ifRemoved: "r",
                                  parts: [.init(path: "/A/Notes.app", bytes: 5), .init(path: "/p", bytes: 1)], data: [.init(path: "/d", bytes: 100)], app: app)]
        board.toggle(board.findings[0])
    }

    @Test func tickingTheBoxLastsForOneCleanupOnly() {
        #expect(board.selectedBytes == 6)
        board.setData(board.findings[0], true)
        #expect(board.selectedBytes == 106)
        board.took(["/A/Notes.app", "/p", "/d"])
        #expect(board.findings.isEmpty)
        board.gotBack(allExcept: [])
        board.setAll(board.groups[0], true)
        #expect(board.findings.first?.data.count == 1 && board.selectedBytes == 6)
    }

    @Test func dataThatStayedIsStillListedAfterPuttingBack() {
        board.took(["/A/Notes.app", "/p"])
        #expect(board.findings.isEmpty)
        board.gotBack(allExcept: ["/p"])
        #expect(board.findings.first?.parts.map(\.path) == ["/A/Notes.app"] && board.findings.first?.data.map(\.path) == ["/d"])
    }

    @Test func aPartlyMovedAppIsListedAsLeftovers() {
        board.setData(board.findings[0], true)
        board.took(["/A/Notes.app", "/d"])
        #expect(board.findings.first?.name == "Notes leftovers" && board.findings.first?.parts.map(\.path) == ["/p"])
        #expect(board.findings.first?.data.isEmpty == true && board.selected.isEmpty)
    }
}

/// The real app model with a throwaway home.
@MainActor @Suite struct AppModelTests {
    let home: FakeHome
    let model: AppModel
    let scanners: Scanners
    let cleaner: Cleaner

    init() throws {
        home = try FakeHome()
        try home.file("AllApps/Notes.app/Contents/MacOS/main")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.fettletest"], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: home.full("AllApps/Notes.app/Contents/Info.plist")))
        try home.file("Library/Preferences/com.example.fettletest.plist")
        try home.file("Library/Application Support/Notes/novel")
        try home.file("Library/Caches/x/a")
        let apps = home.full("AllApps")
        scanners = Scanners(
            caches: Scanner(home: home.url, rules: [rule("x", ["~/Library/Caches/x"])], minimumBytes: 1),
            projects: ProjectScanner(home: home.url, kinds: []),
            apps: AppScanner(home: home.url, applications: apps, systemApplications: home.full("SystemApps"), systemLibrary: home.full("SystemLibrary"),
                             minimumBytes: 1, lastOpened: { _ in nil }, copies: { _ in [] }))
        cleaner = Cleaner(home: home.url, applications: apps, trashCan: FakeTrash(folder: home.full(".Trash"), returned: home.full(".Trash"), afterTrashing: { _ in }),
                          historyFile: home.historyFile)
        model = AppModel(scanners: scanners, cleaner: cleaner)
    }

    private func scanApps() async throws -> Finding {
        model.page = .apps
        await model.apps.scanTask?.value
        return try #require(model.apps.findings.first)
    }

    @Test func choicesCannotChangeWhileThingsAreMoving() async throws {
        let notes = try await scanApps()
        model.apps.toggle(notes)
        let moving = Task { await model.moveToTrash(model.apps) }
        let deadline = Date().addingTimeInterval(10)
        while !model.isWorking, Date() < deadline { await Task.yield() }
        #expect(model.isWorking && model.apps.isLocked)
        // Too late to change anything, so the boxes have to stay as they are. Ticked after the press isn't asked for.
        model.apps.setData(notes, true)
        model.apps.toggle(notes)
        #expect(!model.apps.withData.contains(notes.id) && model.apps.selected == [notes.id])
        await moving.value
        #expect(!home.exists("AllApps/Notes.app") && home.exists("Library/Application Support/Notes/novel"))
        #expect(!model.apps.isLocked && !model.isWorking && model.apps.findings.isEmpty && model.problems.isEmpty)
    }

    @Test func aSecondCopyInstalledMeanwhileIsListedInsteadOfLeftovers() async throws {
        model.apps.toggle(try await scanApps())
        try FileManager.default.copyItem(atPath: home.full("AllApps/Notes.app"), toPath: home.full("AllApps/Notes 2.app"))
        await model.moveToTrash(model.apps)
        #expect(home.exists("Library/Preferences/com.example.fettletest.plist"))
        #expect(model.apps.findings.map(\.name) == ["Notes 2"] && model.apps.findings.first?.parts.count == 2)
        #expect(model.problems.count == 1)
    }

    @Test func puttingBackAnOlderCleanupRefreshesTheList() async throws {
        model.apps.toggle(try await scanApps())
        await model.moveToTrash(model.apps)
        let older = try #require(model.apps.latest)
        model.scan(model.apps)
        await model.apps.scanTask?.value
        #expect(model.apps.findings.isEmpty)
        model.page = .history
        await model.putBack(older)
        #expect(try await scanApps().name == "Notes")
    }

    @Test func puttingBackShowsACopyThatAppearedMeanwhile() async throws {
        model.apps.toggle(try await scanApps())
        try FileManager.default.copyItem(atPath: home.full("AllApps/Notes.app"), toPath: home.full("AllApps/Notes 2.app"))
        await model.moveToTrash(model.apps)
        await model.putBack(try #require(model.apps.latest))
        await model.apps.scanTask?.value
        #expect(Set(model.apps.findings.map(\.name)) == ["Notes", "Notes 2"])
    }

    @Test func leftoversDisappearWhenTheAppIsInstalledAgain() async throws {
        let notes = try await scanApps()
        try FileManager.default.moveItem(atPath: home.full("AllApps/Notes.app"), toPath: home.full("Notes.app"))
        let leftovers = scanners.apps.refreshed([notes], running: Running())
        #expect(leftovers.map(\.name) == ["Notes leftovers"])
        try FileManager.default.moveItem(atPath: home.full("Notes.app"), toPath: home.full("AllApps/Notes.app"))
        #expect(scanners.apps.refreshed(leftovers, running: Running()) == [notes])
    }

    @Test func pressingMoveWithOnlySavedDataLeftSaysWhy() async throws {
        let notes = try await scanApps()
        for path in ["AllApps/Notes.app", "Library/Preferences/com.example.fettletest.plist"] { try FileManager.default.removeItem(atPath: home.full(path)) }
        let rest = try #require(scanners.apps.refreshed([notes], running: Running()).first?.keeping([home.full("Library/Preferences/com.example.fettletest.plist"), home.full("Library/Application Support/Notes")]))
        let report = await scanners.moveToTrash([rest], using: cleaner) { Running() }
        #expect(report.cleanup == nil && report.problems.first?.reason.contains("unless you tick its box") == true)
        #expect(home.exists("Library/Application Support/Notes/novel"))
        let ticked = await scanners.moveToTrash([rest], withData: [rest.id], using: cleaner) { Running() }
        #expect(ticked.cleanup?.items.count == 1 && !home.exists("Library/Application Support/Notes"))
    }

    @Test func plainCachesStillWork() async throws {
        model.scan(model.clean)
        await model.clean.scanTask?.value
        #expect(model.clean.selected == ["x"])
        await model.moveToTrash(model.clean)
        #expect(!home.exists("Library/Caches/x") && model.clean.findings.isEmpty)
        await model.putBack(try #require(model.clean.latest))
        #expect(home.exists("Library/Caches/x/a") && model.clean.findings.count == 1)
    }
}
