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
        board.withData = ["app/Notes"]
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
        board.withData = ["app/Notes"]
        board.took(["/A/Notes.app", "/d"])
        #expect(board.findings.first?.name == "Notes leftovers" && board.findings.first?.parts.map(\.path) == ["/p"])
        #expect(board.findings.first?.data.isEmpty == true && board.selected.isEmpty)
    }
}
