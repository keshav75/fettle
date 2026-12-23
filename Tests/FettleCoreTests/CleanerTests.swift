import Foundation
import Testing
@testable import FettleCore

@Suite struct CleanerTests {
    let home: FakeHome
    init() throws { home = try FakeHome() }

    /// Moves `Library/Caches/x` to the Trash and lets go of the history, as if Fettle had quit.
    private func trashX() async throws -> Cleanup {
        try home.file("Library/Caches/x/old")
        return try #require(await home.cleaner().moveToTrash([finding(home.full("Library/Caches/x"))]).cleanup)
    }

    // MARK: Undo

    @Test func undoWorksAfterARestart() async throws {
        let cleanup = try await trashX()
        #expect(!home.exists("Library/Caches/x"))
        let restarted = home.cleaner()
        #expect(await restarted.history().count == 1)
        expectNoProblems(await restarted.putBack(cleanup: cleanup.id))
        #expect(home.exists("Library/Caches/x/old"))
        #expect(await restarted.history()[0].items[0].state == .putBack)
    }

    @Test func undoSurvivesTheDiskGettingANewNumber() async throws {
        // macOS can number disks differently after a restart. Older histories saved that number.
        let cleanup = try await trashX()
        try home.editHistory { $0["device"] = 999 }
        expectNoProblems(await home.cleaner().putBack(cleanup: cleanup.id))
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func undoRecordsTheNewerCopyItReplaces() async throws {
        let cleanup = try await trashX()
        try home.file("Library/Caches/x/new")
        let cleaner = home.cleaner()
        let report = await cleaner.putBack(cleanup: cleanup.id)
        #expect(report.problems.isEmpty && report.notes.count == 1)
        #expect(home.exists("Library/Caches/x/old") && !home.exists("Library/Caches/x/new"))

        let items = await cleaner.history()[0].items
        #expect(items.map(\.state) == [.putBack, .inTrash])
        #expect(items[1].wasReplaced == true)
        expectNoProblems(await cleaner.putBack(cleanup: cleanup.id, item: items[1].id))
        #expect(home.exists("Library/Caches/x/new"))
    }

    @Test func puttingEverythingBackTwiceDoesNotSwapTheCopies() async throws {
        let cleanup = try await trashX()
        try home.file("Library/Caches/x/new")
        let cleaner = home.cleaner()
        async let first = cleaner.putBack(cleanup: cleanup.id)
        async let second = cleaner.putBack(cleanup: cleanup.id) // A double-click.
        _ = await (first, second)
        #expect(home.exists("Library/Caches/x/old") && !home.exists("Library/Caches/x/new"))
        _ = await cleaner.putBack(cleanup: cleanup.id) // Checked after each press, because two swaps cancel out.
        #expect(home.exists("Library/Caches/x/old") && !home.exists("Library/Caches/x/new"))
        #expect(await cleaner.history()[0].canPutAllBack == false)
    }

    @Test func undoWorksIfTheTrashIsReachedThroughALink() async throws {
        try FileManager.default.createSymbolicLink(atPath: home.full("bin"), withDestinationPath: home.full(".Trash"))
        try home.file("Library/Caches/x/old")
        let cleaner = home.cleaner(trash: "bin")
        let cleanup = try #require(await cleaner.moveToTrash([finding(home.full("Library/Caches/x"))]).cleanup)
        #expect(await cleaner.history()[0].items[0].state == .inTrash)
        expectNoProblems(await cleaner.putBack(cleanup: cleanup.id))
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func aPutBackThatWasNotSavedIsStillRecognised() async throws {
        let cleanup = try await trashX()
        expectNoProblems(await home.cleaner().putBack(cleanup: cleanup.id))
        try home.editHistory { $0["state"] = "inTrash" }
        #expect(await home.cleaner().history()[0].items[0].state == .putBack)
    }

    @Test func undoWaitsUntilTheAppIsClosedIfItMadeANewCopy() async throws {
        let cleanup = try await trashX()
        try home.file("Library/Caches/x/new")
        let cleaner = home.cleaner()
        for use in [Use(blockedBy: ["Chrome"]), Use(busyPaths: [home.full("Library/Caches/x"): ["Chrome"]])] {
            #expect(await cleaner.putBack(cleanup: cleanup.id, use: ["test": use]).problems.count == 1)
            #expect(home.exists("Library/Caches/x/new") && !home.exists("Library/Caches/x/old"))
        }
        expectNoProblems(await cleaner.putBack(cleanup: cleanup.id))
    }

    @Test func anUnreadableTrashIsNotMistakenForAnEmptyOne() async throws {
        let cleanup = try await trashX()
        chmod(home.full(".Trash"), 0)
        let cleaner = home.cleaner()
        #expect(await cleaner.history()[0].items[0].state == .inTrash)
        #expect(await cleaner.putBack(cleanup: cleanup.id).problems.count == 1)
        #expect(await cleaner.deleteForGood(cleanup: cleanup.id).problems.count == 1)
        chmod(home.full(".Trash"), 0o755)
        expectNoProblems(await cleaner.putBack(cleanup: cleanup.id))
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func anEmptiedTrashIsNoticedAndNothingElseIsTouched() async throws {
        let cleanup = try await trashX()
        let trashPath = cleanup.items[0].trashPath
        // Someone emptied the Trash, then trashed something else that got the same name.
        try FileManager.default.moveItem(atPath: trashPath, toPath: home.full("elsewhere"))
        try home.file(".Trash/x/precious")
        let cleaner = home.cleaner()
        #expect(await cleaner.history()[0].items[0].state == .gone)
        _ = await cleaner.putBack(cleanup: cleanup.id)
        _ = await cleaner.deleteForGood(cleanup: cleanup.id)
        #expect(home.exists(".Trash/x/precious"))
    }

    // MARK: Moving

    @Test func aFolderSwappedForALinkIsLeftAlone() async throws {
        try home.file("Documents/a")
        try home.file("Library/Caches/x/a")
        let found = finding(home.full("Library/Caches/x"))
        try FileManager.default.removeItem(atPath: home.full("Library/Caches/x"))
        try FileManager.default.createSymbolicLink(atPath: home.full("Library/Caches/x"), withDestinationPath: home.full("Documents"))
        let report = await home.cleaner().moveToTrash([found])
        #expect(report.cleanup == nil && report.problems.count == 1)
        #expect(home.exists("Documents/a") && home.exists("Library/Caches/x"))
    }

    @Test func personalFilesAreRefusedEvenIfAskedFor() async throws {
        try home.file("Documents/a")
        let report = await home.cleaner().moveToTrash([finding(home.full("Documents"))])
        #expect(report.cleanup == nil && home.exists("Documents/a"))
        #expect(await home.cleaner().history().isEmpty)
    }

    @Test func thingsInUseAreSkippedAndTheRestContinues() async throws {
        for name in ["open", "closed", "log1", "log2"] { try home.file("Library/Caches/\(name)/a") }
        let logs = finding(home.full("Library/Caches/log1"), home.full("Library/Caches/log2"), id: "logs")
        let report = await home.cleaner().moveToTrash(
            [finding(home.full("Library/Caches/open"), id: "open"), finding(home.full("Library/Caches/closed"), id: "closed"), logs],
            use: ["open": Use(blockedBy: ["Slack"]), "logs": Use(busyPaths: [home.full("Library/Caches/log1"): ["Slack"]])])
        #expect(report.problems.map(\.name) == ["open", "logs"])
        #expect(home.exists("Library/Caches/open") && home.exists("Library/Caches/log1"))
        #expect(!home.exists("Library/Caches/closed") && !home.exists("Library/Caches/log2"))

        let moved = Set(try #require(report.cleanup).items.map(\.originalPath))
        #expect(moved == [home.full("Library/Caches/closed"), home.full("Library/Caches/log2")])
        #expect(logs.keeping([home.full("Library/Caches/log1")])?.parts.count == 1 && logs.keeping([]) == nil)
    }

    // MARK: Keeping the record

    @Test func nothingMovesIfTheHistoryCannotBeSaved() async throws {
        try home.file("Library/Caches/x/a")
        try home.file("support") // A file where the history folder should be.
        let report = await home.cleaner().moveToTrash([finding(home.full("Library/Caches/x"))])
        #expect(report.cleanup == nil && report.problems.count == 1)
        #expect(home.exists("Library/Caches/x/a"))
    }

    @Test func aMoveThatCannotBeRecordedIsUndoneAndStopsTheRest() async throws {
        try home.file("Library/Caches/x/a")
        try home.file("Library/Caches/y/a")
        let support = home.full("support")
        let cleaner = home.cleaner(afterTrashing: { _ in chmod(support, 0o555) }) // The disk fills up mid-move.
        let report = await cleaner.moveToTrash([finding(home.full("Library/Caches/x"), id: "x"), finding(home.full("Library/Caches/y"), id: "y")])
        #expect(report.problems.count == 1 && report.cleanup == nil)
        #expect(home.exists("Library/Caches/x/a") && home.exists("Library/Caches/y/a") && home.trashed.isEmpty)
    }

    @Test(arguments: ["x", "x 21.30.05"]) func aCrashRightAfterMovingKeepsUndo(_ trashName: String) async throws {
        let cleanup = try await trashX()
        // The crash: moved, but only the intention was saved. Finder may also have changed the name.
        try home.editHistory { $0["state"] = "moving"; $0["trashPath"] = "" }
        if trashName != "x" { try FileManager.default.moveItem(atPath: home.full(".Trash/x"), toPath: home.full(".Trash/\(trashName)")) }
        expectNoProblems(await home.cleaner().putBack(cleanup: cleanup.id))
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func aCrashIsSortedOutLaterIfTheTrashCannotBeReadYet() async throws {
        let cleanup = try await trashX()
        try home.editHistory { $0["state"] = "moving"; $0["trashPath"] = "" }
        try FileManager.default.moveItem(atPath: home.full(".Trash/x"), toPath: home.full(".Trash/x 2"))
        chmod(home.full(".Trash"), 0)
        #expect(await home.cleaner().history()[0].items[0].state == .moving)
        chmod(home.full(".Trash"), 0o755)
        let cleaner = home.cleaner()
        #expect(await cleaner.history()[0].items[0].state == .inTrash)
        expectNoProblems(await cleaner.putBack(cleanup: cleanup.id))
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func aMoveThatReportsAnErrorButHappenedCanBeUndone() async throws {
        try home.file("Library/Caches/x/old")
        let cleaner = home.cleaner(afterTrashing: { _ in throw CocoaError(.fileWriteUnknown) })
        let report = await cleaner.moveToTrash([finding(home.full("Library/Caches/x"))])
        #expect(report.problems.count == 1)
        expectNoProblems(await cleaner.putBack(cleanup: try #require(report.cleanup).id))
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func aCrashRightBeforeMovingLeavesNoTrace() async throws {
        let cleanup = try await trashX()
        expectNoProblems(await home.cleaner().putBack(cleanup: cleanup.id))
        try home.editHistory { $0["state"] = "moving"; $0["trashPath"] = "" }
        #expect(await home.cleaner().history().isEmpty)
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func aSecondCopyOfFettleCannotOverwriteTheHistory() async throws {
        try home.file("Library/Caches/x/a")
        try home.file("Library/Caches/y/a")
        let first = home.cleaner(), second = home.cleaner()
        _ = await first.moveToTrash([finding(home.full("Library/Caches/x"))])
        let refused = await second.moveToTrash([finding(home.full("Library/Caches/y"))])
        #expect(refused.problems.map(\.name) == ["Fettle is open twice"] && home.exists("Library/Caches/y/a"))
        #expect(await second.check()?.name == "Fettle is open twice")
        #expect(await second.history().count == 1)
        _ = await first.history() // Keeps the first copy open until here.
    }

    /// Like a folder kept in iCloud. The app may make its folder again before anything is put back.
    @Test(arguments: [false, true]) func aSeparateTrashCanBeUndoneFrom(_ isRemade: Bool) async throws {
        try home.file("Library/Caches/x/old")
        try home.file("Cloud/.Trash/a")
        let trash = ElsewhereTrash(folder: home.full(".Trash"), other: home.full("Cloud/.Trash"))
        let cleaner = Cleaner(home: home.url, trashCan: trash, historyFile: home.historyFile)
        let report = await cleaner.moveToTrash([finding(home.full("Library/Caches/x"))])
        expectNoProblems(report)
        #expect(!home.exists("Library/Caches/x") && home.exists("Cloud/.Trash/x/old"))
        if isRemade { try home.file("Library/Caches/x/new") }
        #expect(await cleaner.history().first?.items.map(\.state) == [.inTrash])
        expectNoProblems(await cleaner.putBack(cleanup: try #require(report.cleanup).id))
        #expect(home.exists("Library/Caches/x/old") && !home.exists("Library/Caches/x/new"))
        #expect(home.exists("Cloud/.Trash/x 2/new") == isRemade)
    }

    @Test func aSeparateTrashIsFoundAgainAfterACrash() async throws {
        try home.file("Library/Caches/x/old")
        try home.file("Cloud/.Trash/a")
        let path = home.full("Library/Caches/x"), identity = try Identity(path)
        // What's saved if the power goes right after macOS moved it.
        let item = TrashedItem(findingID: "x", name: "x", originalPath: path, bytes: 1, inode: identity.inode, created: identity.created, state: .moving)
        try home.file("support/a")
        try HistoryStore(file: home.historyFile).save([Cleanup(items: [item])])
        try FileManager.default.moveItem(atPath: path, toPath: home.full("Cloud/.Trash/x"))
        let cleaner = home.cleaner(), history = await cleaner.history()
        #expect(history.first?.items.first?.state == .inTrash)
        expectNoProblems(await cleaner.putBack(cleanup: try #require(history.first).id))
        #expect(home.exists("Library/Caches/x/old"))
    }

    @Test func onlyThingsInATrashAreDeletedForGood() async throws {
        for (other, isDeleted) in [("Cloud/.Trash", true), ("Somewhere", false)] {
            try home.file("Library/Caches/x/old")
            try home.file(other + "/a")
            try? FileManager.default.removeItem(at: home.historyFile)
            let cleaner = Cleaner(home: home.url, trashCan: ElsewhereTrash(folder: home.full(".Trash"), other: home.full(other)), historyFile: home.historyFile)
            let cleanup = try #require(await cleaner.moveToTrash([finding(home.full("Library/Caches/x"))]).cleanup)
            let report = await cleaner.deleteForGood(cleanup: cleanup.id)
            #expect(home.exists(other + "/x/old") != isDeleted && home.exists(other + "/a"))
            #expect(report.problems.isEmpty == isDeleted)
        }
    }

    @Test func waitsForACopyThatIsJustQuitting() async throws {
        try home.file("support/x")
        let lock = open(home.full("support/lock"), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        #expect(flock(lock, LOCK_EX | LOCK_NB) == 0)
        Thread.detachNewThread {
            usleep(200_000)
            flock(lock, LOCK_UN)
            close(lock)
        }
        #expect(await home.cleaner().check() == nil)
    }

    @Test func aDamagedHistoryIsKeptAsideAndAnUnreadableOneIsNotReplaced() async throws {
        let cleanup = try await trashX()
        chmod(home.historyFile.path, 0)
        try home.file("Library/Caches/y/a")
        #expect(await home.cleaner().moveToTrash([finding(home.full("Library/Caches/y"))]).problems.count == 1)
        #expect(home.exists("Library/Caches/y/a"))
        #expect(await home.cleaner().check() != nil) // Said straight away, not shown as "no history".
        chmod(home.historyFile.path, 0o644)
        #expect(await home.cleaner().history().map(\.id) == [cleanup.id])

        try Data("not json".utf8).write(to: home.historyFile)
        #expect(await home.cleaner().history().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: home.full("support"))
        #expect(names.contains { $0.hasPrefix("history-damaged-") })
    }

    // MARK: Deleting for good

    @Test func deleteForGoodHandlesReadOnlyFoldersAndSparesTheRest() async throws {
        try home.file("go/pkg/mod/lib/a")
        try home.file(".Trash/mine/a")
        chmod(home.full("go/pkg/mod/lib/a"), 0o444)
        chmod(home.full("go/pkg/mod/lib"), 0o555)
        let cleaner = home.cleaner()
        let cleanup = try #require(await cleaner.moveToTrash([finding(home.full("go/pkg/mod"))]).cleanup)
        expectNoProblems(await cleaner.deleteForGood(cleanup: cleanup.id))
        #expect(home.trashed == ["mine"])
        #expect(await cleaner.history()[0].items[0].state == .deleted)
    }

    @Test func aHalfDeletedItemCanOnlyBeFinishedNotPutBack() async throws {
        for index in 0..<20 { try home.file("Library/Caches/x/\(index)") }
        let locked = try home.file("Library/Caches/x/zz/locked")
        let cleanup = try await trashX()
        let inTrash = locked.replacingOccurrences(of: "Library/Caches/x", with: ".Trash/x")
        chflags(inTrash, UInt32(UF_IMMUTABLE))
        #expect(await home.cleaner().deleteForGood(cleanup: cleanup.id).problems.count == 1)

        let restarted = home.cleaner()
        #expect(await restarted.history()[0].items[0].state == .deleting)
        _ = await restarted.putBack(cleanup: cleanup.id)
        #expect(!home.exists("Library/Caches/x"))
        chflags(inTrash, 0)
        expectNoProblems(await restarted.deleteForGood(cleanup: cleanup.id))
        #expect(home.trashed.isEmpty)
        #expect(await restarted.history()[0].items[0].state == .deleted)
    }

    @Test func aTamperedHistoryCannotDeleteOutsideTheTrash() async throws {
        let cleanup = try await trashX()
        try home.file("Documents/a")
        let documents = try Identity(home.full("Documents"))
        try home.editHistory {
            $0["trashPath"] = home.full("Documents")
            $0["inode"] = documents.inode
            $0["created"] = documents.created
        }
        _ = await home.cleaner().deleteForGood(cleanup: cleanup.id)
        #expect(home.exists("Documents/a"))
    }
}

/// Uses the real Trash with a dummy folder made for the test. Off unless `FETTLE_REAL_TRASH=1`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FETTLE_REAL_TRASH"] == "1"))
struct RealTrashTests {
    @Test func movesPutsBackAndDeletesItsOwnDummyFolder() async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let folder = home.appendingPathComponent("Library/Caches/fettle-selftest-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: folder.appendingPathComponent("dummy"))
        defer { try? fm.removeItem(at: folder) }
        let history = fm.temporaryDirectory.appendingPathComponent("fettle-\(UUID().uuidString)/history.json")
        defer { try? fm.removeItem(at: history.deletingLastPathComponent()) }

        let cleaner = Cleaner(home: home, trashCan: SystemTrash(home: home), historyFile: history)
        let first = try #require(await cleaner.moveToTrash([finding(folder.path)]).cleanup)
        #expect(!fm.fileExists(atPath: folder.path))
        expectNoProblems(await cleaner.putBack(cleanup: first.id))
        #expect(fm.fileExists(atPath: folder.appendingPathComponent("dummy").path))
        let second = try #require(await cleaner.moveToTrash([finding(folder.path)]).cleanup)
        expectNoProblems(await cleaner.deleteForGood(cleanup: second.id))
        #expect(!fm.fileExists(atPath: second.items[0].trashPath))
    }
}
