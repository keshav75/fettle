import Foundation
import Testing
@testable import FettleCore

@Suite struct ScannerTests {
    let home: FakeHome
    init() throws { home = try FakeHome() }

    private func scan(_ rules: [Rule], running: Running = Running(), minimum: Int64 = 1) async -> [Finding] {
        let scanner = Scanner(home: home.url, rules: rules, minimumBytes: minimum, appName: { $0 })
        var found: [Finding] = []
        for await case .measured(let finding?) in scanner.scan(running: running) { found.append(finding) }
        return found.sorted { $0.id < $1.id }
    }

    @Test func neverCountsAPathTwice() async throws {
        try home.file("Library/Caches/Google/Chrome/a")
        try home.file("Library/Caches/Google/Other/a")
        try home.file("Library/Caches/Zed/a")
        let found = await scan([
            rule("chrome", ["~/Library/Caches/Google/Chrome"]),
            rule("again", ["~/Library/Caches/Google/Chrome", "~/Library/Caches/google/chrome"]),
            rule("other", ["~/Library/Caches/*"]) { $0.perMatch = true },
        ])
        #expect(found.map(\.id) == ["chrome", "other/Zed"])
    }

    @Test func groupsMatchesUnlessAskedNotTo() async throws {
        try home.file("Library/Caches/a.ShipIt/x")
        try home.file("Library/Caches/b.ShipIt/x")
        let grouped = await scan([rule("updates", ["~/Library/Caches/*.ShipIt"])])
        #expect(grouped.count == 1 && grouped[0].parts.count == 2)
        let separate = await scan([rule("updates", ["~/Library/Caches/*.ShipIt"]) { $0.perMatch = true }])
        #expect(separate.count == 2)
    }

    @Test func respectsExcludeSiblingAndMinimum() async throws {
        try home.file("Library/Caches/keep/a")
        try home.file("Library/Caches/skip/a")
        try home.file("Library/Application Support/Web/Cache/a")
        try home.file("Library/Application Support/Web/Local Storage/a")
        try home.file("Library/Application Support/Game/Cache/a")
        let found = await scan([
            rule("web", ["~/Library/Application Support/*/Cache"]) { $0.perMatch = true; $0.requiresSibling = "Local Storage" },
            rule("other", ["~/Library/Caches/*"]) { $0.perMatch = true; $0.exclude = ["skip"] },
        ])
        #expect(found.map(\.id) == ["other/keep", "web/Web"])
        #expect(await scan([rule("other", ["~/Library/Caches/*"])], minimum: 1_000_000).isEmpty)
    }

    @Test func flagsOpenApps() async throws {
        try home.file("Library/Caches/Google/Chrome/a")
        try home.file("Library/Application Support/Slack/Cache/a")
        let running = Running(apps: [.init(name: "Google Chrome", bundleID: "com.google.Chrome"),
                                     .init(name: "Slack", bundleID: "com.tinyspeck.slackmacgap")], processes: ["java"])
        let found = await scan([
            rule("chrome", ["~/Library/Caches/Google/Chrome"]) { $0.apps = ["com.google.Chrome"]; $0.processes = ["java", "go"] },
            rule("web", ["~/Library/Application Support/*/Cache"]) { $0.perMatch = true },
        ], running: running)
        #expect(found.map(\.blockedBy) == [["Google Chrome", "java"], ["Slack"]])
    }

    @Test func openFilesBlockAnItemWhateverTheAppIsCalled() async throws {
        try home.file("Library/Caches/odd/a")
        try home.file("Library/Logs/quiet/a")
        try home.file("Library/Logs/busy/a")
        let running = Running(openFiles: [.init(path: home.full("Library/Caches/ODD/a"), program: "Slack"),
                                          .init(path: home.full("Library/Logs/busy/a"), program: "Slack"),
                                          .init(path: home.full("Library/Logs/quieter"), program: "Slack")])
        let found = await scan([
            rule("caches", ["~/Library/Caches/*"]) { $0.perMatch = true },
            rule("logs", ["~/Library/Logs/*"]),
        ], running: running)
        #expect(found.map(\.blockedBy) == [["Slack"], []])
        #expect(found[1].parts.map(\.path) == [home.full("Library/Logs/quiet")]) // The busy log is left out.
    }

    @Test @MainActor func seesFilesThatOtherProgramsHaveOpen() async throws {
        let log = NSHomeDirectory() + "/Library/Caches/fettle-selftest-\(UUID().uuidString)"
        FileManager.default.createFile(atPath: log, contents: Data())
        defer { try? FileManager.default.removeItem(atPath: log) }
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", log]
        try tail.run()
        defer { tail.terminate() }
        var seen = false
        for _ in 0..<50 where !seen {
            try await Task.sleep(for: .milliseconds(20))
            seen = await Running.now().openFiles.contains { $0.path == log && $0.program == "tail" }
        }
        #expect(seen)
    }

    @Test func clonesAreOnlyCountedWhenRemovingFreesThem() throws {
        let original = try home.file("Library/Caches/store/a", bytes: 409_600)
        #expect(clonefile(original, home.full("Library/Caches/store/b"), 0) == 0)
        let inside = try #require(Sizer.measure(home.full("Library/Caches/store")))
        #expect(inside.bytes == 409_600 && inside.sharedBytes == 0)
        #expect(clonefile(original, home.full("project-copy"), 0) == 0)
        let outside = try #require(Sizer.measure(home.full("Library/Caches/store")))
        #expect(outside.bytes == 0 && outside.sharedBytes == 409_600)
    }

    @Test func spaceSharedWithAnEditedCopyIsNotPromised() throws {
        let original = try home.file("Library/Caches/store/a", bytes: 409_600)
        #expect(clonefile(original, home.full("project-copy"), 0) == 0)
        let copy = try FileHandle(forUpdating: URL(fileURLWithPath: home.full("project-copy")))
        try copy.write(contentsOf: Data(repeating: 2, count: 4096))
        try copy.synchronize()
        try copy.close()
        let size = try #require(Sizer.measure(home.full("Library/Caches/store")))
        #expect(size.bytes < 100_000 && size.bytes + size.sharedBytes == 409_600)
    }

    @Test func aHardLinkThatIsAlsoClonedElsewhereIsNotPromised() throws {
        let original = try home.file("Library/Caches/store/a", bytes: 409_600)
        #expect(link(original, home.full("Library/Caches/store/b")) == 0)
        #expect(Sizer.measure(home.full("Library/Caches/store"))?.bytes == 409_600)
        #expect(clonefile(original, home.full("project-copy"), 0) == 0)
        let size = try #require(Sizer.measure(home.full("Library/Caches/store")))
        #expect(size.bytes == 0 && size.sharedBytes == 409_600)
    }

    @Test @MainActor func seesProgramsRunningFromInsideACache() async throws {
        let folder = NSHomeDirectory() + "/Library/Caches/fettle-selftest-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let program = Process()
        program.executableURL = URL(fileURLWithPath: folder + "/worker")
        program.arguments = ["30"]
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: folder + "/worker")
        // macOS may stop a copy of one of its own programs, unless the copy has a signature of its own.
        let signing = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", folder + "/worker"])
        signing.waitUntilExit()
        try #require(signing.terminationStatus == 0)
        try program.run()
        defer { program.terminate() }
        let running = await Running.now()
        #expect(running.use(of: rule("a", [folder]), folder: nil, paths: [folder]).blockedBy == ["worker"])
    }

    @Test func hardLinksAreOnlyCountedWhenRemovingFreesThem() throws {
        try home.file("Library/Caches/store/inside", bytes: 40_960)
        let shared = try home.file("Library/Caches/store/shared", bytes: 81_920)
        let fm = FileManager.default
        try fm.linkItem(atPath: home.full("Library/Caches/store/inside"), toPath: home.full("Library/Caches/store/inside2"))
        try fm.linkItem(atPath: shared, toPath: home.full("project-copy"))
        let size = try #require(Sizer.measure(home.full("Library/Caches/store")))
        #expect(size.bytes == 40_960)
        #expect(size.sharedBytes == 81_920)
    }

    @Test func measuringNeverFollowsLinks() throws {
        try home.file("Documents/big", bytes: 1_000_000)
        try home.file("Library/Caches/x/small", bytes: 4096)
        try FileManager.default.createSymbolicLink(atPath: home.full("Library/Caches/x/link"), withDestinationPath: home.full("Documents"))
        let size = try #require(Sizer.measure(home.full("Library/Caches/x")))
        #expect(size.bytes < 100_000)
        #expect(Sizer.measure(home.full("Documents"), isCancelled: { true }) != nil) // fewer files than one check interval
    }
}
