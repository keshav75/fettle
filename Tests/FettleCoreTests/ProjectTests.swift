import Foundation
import Testing
@testable import FettleCore

@Suite struct ProjectTests {
    let home: FakeHome
    let kinds: [ProjectKind]
    init() throws {
        home = try FakeHome()
        kinds = try ProjectKind.load()
    }

    /// Makes everything in a folder look as if nobody had touched it for this long.
    private func age(_ relative: String, days: Double) throws {
        let date = Date().addingTimeInterval(-days * 86_400)
        let root = home.full(relative)
        let inside = FileManager.default.enumerator(atPath: root)?.compactMap { ($0 as? String).map { root + "/" + $0 } } ?? []
        for path in inside + [root] {
            try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: path)
        }
    }

    private func scanner(extra: [String] = []) -> ProjectScanner {
        ProjectScanner(home: home.url, kinds: kinds, extraFolders: extra, minimumBytes: 1)
    }

    private func scan(_ scanner: ProjectScanner? = nil, running: Running = Running()) async -> (found: [Finding], recent: Int) {
        var found: [Finding] = [], recent = 0
        for await event in (scanner ?? self.scanner()).scan(running: running) {
            if case .measured(let finding?) = event { found.append(finding) }
            if case .recent(let count) = event { recent = count }
        }
        return (found, recent)
    }

    /// A git index the way git writes it, as far as Fettle reads it.
    private func index(_ relative: String, version: UInt8 = 2, _ paths: [String]) throws {
        try home.file(relative + "/.git/HEAD")
        var data = Data("DIRC".utf8) + Data([0, 0, 0, version, 0, 0, 0, UInt8(paths.count)])
        for path in paths { data += Data(count: 62) + Data(path.utf8) + Data([0]) }
        try data.write(to: URL(fileURLWithPath: home.full(relative + "/.git/index")))
    }

    // MARK: Rules

    @Test func everyKindIsCompleteAndAllowed() {
        #expect(Set(kinds.map(\.id)).count == kinds.count)
        for kind in kinds {
            #expect(PathGuard.projectFolders.contains(kind.folder.lowercased()), "\(kind.id)")
            #expect(!kind.beside.isEmpty && kind.what.hasSuffix("."), "\(kind.id)")
            #expect(kind.consequence != .redownloads || kind.restore != nil, "\(kind.id) must say how to get it back")
        }
    }

    // MARK: What is offered

    @Test func findsAnOldProjectAndSaysHowToGetItBack() async throws {
        try home.file("Code/shop/package.json")
        try home.file("Code/shop/pnpm-lock.yaml")
        try home.file("Code/shop/src/index.js")
        try home.file("Code/shop/node_modules/a/index.js")
        try home.file("Code/shop/.next/build")
        try age("Code/shop", days: 100)
        let (found, recent) = await scan()
        let shop = try #require(found.first)
        #expect(found.count == 1 && recent == 0 && shop.name == "shop" && shop.place == .project)
        #expect(Set(shop.parts.map(\.path)) == [home.full("Code/shop/node_modules"), home.full("Code/shop/.next")])
        #expect(shop.consequence == .redownloads && shop.ifRemoved.contains("`pnpm install`"))
        #expect(abs(shop.changed!.timeIntervalSinceNow + 100 * 86_400) < 60)
    }

    @Test(arguments: ["src/index.js", "node_modules/new/index.js", ".git/index", ".git/FETCH_HEAD", "a/b/c/d/e/f/g/h/deep.js"])
    func anyRecentChangeMeansTheProjectIsInUse(_ changed: String) async throws {
        try home.file("Code/shop/package.json")
        try home.file("Code/shop/node_modules/a/index.js")
        try index("Code/shop", ["package.json"])
        try age("Code/shop", days: 100)
        #expect(await scan().found.count == 1)
        if home.exists("Code/shop/" + changed) {
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: home.full("Code/shop/" + changed))
        } else {
            try home.file("Code/shop/" + changed)
        }
        let (found, recent) = await scan()
        #expect(found.isEmpty && recent == 1)
    }

    @Test(arguments: [
        "Code/a/node_modules/x",                     // No package.json next to it.
        "Code/a/build/x", "Code/a/target/x",         // Could be anything.
        "Code/a/venv/x",                             // Not a Python environment.
        "node_modules/x",                            // Directly in home.
        ".hidden/a/node_modules/x", "Library/a/node_modules/x", "Applications/a/node_modules/x",
        "Code/Some.app/node_modules/x", "go/pkg/mod/a/node_modules/x",
    ])
    func withoutProofNothingIsOffered(_ file: String) async throws {
        try home.file(file)
        if !file.hasPrefix("Code/a/") {
            try home.file(((file as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/package.json")
        } else {
            try home.file("Code/a/README.md")
            try home.file("Code/a/.git/HEAD")
        }
        try age("", days: 100)
        #expect(await scan().found.isEmpty)
    }

    @Test func foldersSavedInGitAreLeftAlone() async throws {
        try home.file("Code/app/ios/Podfile.lock")
        try home.file("Code/app/ios/Pods/a")
        try home.file("Code/app/package.json")
        try home.file("Code/app/node_modules/a")
        try index("Code/app", ["ios/Podfile.lock", "ios/Pods/a", "package.json"])
        try age("Code/app", days: 100)
        #expect(await scan().found.first?.parts.map(\.path) == [home.full("Code/app/node_modules")])
        try index("Code/app", version: 4, ["package.json"]) // Can't be read, so nothing is offered.
        try age("Code/app", days: 100)
        #expect(await scan().found.isEmpty)
    }

    @Test func aRepositoryWithManyPackagesIsOneItem() async throws {
        try index("Code/mono", ["package.json"])
        for file in ["package.json", "yarn.lock", "node_modules/a", "apps/web/package.json", "apps/web/node_modules/a",
                     "apps/api/Cargo.toml", "apps/api/target/a"] { try home.file("Code/mono/" + file) }
        try age("Code/mono", days: 100)
        let found = await scan().found
        #expect(found.count == 1 && found[0].parts.count == 3)
        #expect(found[0].ifRemoved.contains("`yarn install` and `cargo build` in apps/api"), "\(found[0].ifRemoved)")
    }

    @Test func aRepositoryInsideAnotherHasItsOwnAge() async throws {
        for project in ["Code/outer", "Code/outer/vendor/inner"] {
            try index(project, ["package.json"])
            try home.file(project + "/package.json")
            try home.file(project + "/node_modules/a")
        }
        try age("Code/outer", days: 100)
        try home.file("Code/outer/vendor/inner/src/new.js")
        let (found, recent) = await scan()
        #expect(found.map(\.name) == ["outer"] && recent == 1)
        #expect(found[0].parts.map(\.path) == [home.full("Code/outer/node_modules")])
    }

    @Test func foldersThatMacOSAsksAboutAreOnlySearchedWhenAdded() async throws {
        try home.file("Documents/site/package.json")
        try home.file("Documents/site/node_modules/a")
        try age("Documents", days: 100)
        #expect(await scan().found.isEmpty)
        #expect(await scan(scanner(extra: [home.full("Documents")])).found.count == 1)
        #expect(scanner(extra: [home.full("Documents"), home.full("Documents/site")]).searchFolders == [home.full("Documents")])
    }

    @Test func onlyFoldersThatCouldHoldProjectsCanBeAdded() throws {
        for folder in ["Documents/work", "Library/x", ".ssh", "Pictures"] { try home.file(folder + "/a") }
        try FileManager.default.createSymbolicLink(atPath: home.full("shortcut"), withDestinationPath: home.full("Documents/work"))
        #expect(scanner().searchable(home.full("shortcut")) == home.full("Documents/work"))
        for folder in [home.path, home.full("Library/x"), home.full(".ssh"), home.full("Pictures"), "/Applications", home.full("missing")] {
            #expect(scanner().searchable(folder) == nil, "\(folder)")
        }
    }

    @Test func aProgramWorkingInTheProjectBlocksItButATerminalDoesNot() async throws {
        try home.file("Code/shop/package.json")
        try home.file("Code/shop/node_modules/a")
        try age("Code/shop", days: 100)
        let shop = home.full("Code/shop")
        let running = Running(workingFolders: [.init(path: shop, program: "node"), .init(path: shop, program: "zsh"),
                                               .init(path: shop + "-2", program: "ruby")])
        #expect(await scan(running: running).found.first?.blockedBy == ["node"])
        #expect(scanner().use(of: "project/" + shop, running: running).blockedBy == ["node"])
    }

    // MARK: Moving

    @Test func movesAndPutsBackWithoutTouchingTheCode() async throws {
        try home.file("Code/shop/package.json")
        try home.file("Code/shop/node_modules/a")
        try age("Code/shop", days: 100)
        let cleaner = home.cleaner()
        let cleanup = try #require(await cleaner.moveToTrash(await scan().found).cleanup)
        #expect(!home.exists("Code/shop/node_modules") && home.exists("Code/shop/package.json"))
        #expect(await cleaner.putBack(cleanup: cleanup.id).problems.isEmpty)
        #expect(home.exists("Code/shop/node_modules/a"))
        #expect(await scan().found.count == 1) // Going to the Trash and back doesn't count as using it.
    }

    @Test func doesNotRecreateAProjectThatIsGone() async throws {
        try home.file("Code/shop/package.json")
        try home.file("Code/shop/node_modules/a")
        try age("Code/shop", days: 100)
        let cleaner = home.cleaner()
        let cleanup = try #require(await cleaner.moveToTrash(await scan().found).cleanup)
        try FileManager.default.removeItem(atPath: home.full("Code/shop"))
        #expect(await cleaner.putBack(cleanup: cleanup.id).problems.count == 1)
        #expect(!home.exists("Code/shop") && home.trashed == ["node_modules"])
    }

    @Test(arguments: ["Code/shop", "Code/shop/src", "node_modules", "Library/x/node_modules", "Code/x/node_modules/y/node_modules",
                      "Code/.git/build", "Library/Caches/x"])
    func theGuardRefusesEverythingElseInAProject(_ path: String) throws {
        try home.file(path + "/a")
        #expect(throws: PathGuard.Refusal.self) { try PathGuard(home: home.url).check(home.full(path), in: .project) }
    }

    @Test func aLinkedFolderIsRefused() async throws {
        try home.file("Code/shop/package.json")
        try home.file("Documents/a")
        try FileManager.default.createSymbolicLink(atPath: home.full("Code/shop/node_modules"), withDestinationPath: home.full("Documents"))
        #expect(throws: PathGuard.Refusal.link) { try PathGuard(home: home.url).check(home.full("Code/shop/node_modules"), in: .project) }
        #expect(await scan().found.isEmpty)
    }
}
