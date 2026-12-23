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

    private func age(_ relative: String, days: Double = 100) throws { try home.age(relative, days: days) }

    private func scanner(extra: [String] = []) -> ProjectScanner {
        ProjectScanner(home: home.url, kinds: kinds, extraFolders: extra, minimumBytes: 1)
    }

    private func scan(_ scanner: ProjectScanner? = nil, running: Running = Running()) async -> (found: [Finding], recent: Int) {
        var found: [Finding] = [], recent = 0
        for await event in (scanner ?? self.scanner()).scan(running: running) {
            if case .measured(let finding?) = event { found.append(finding) }
            if case .recent(let count) = event { recent += count }
        }
        return (found, recent)
    }

    private func offered(_ scanner: ProjectScanner? = nil) async -> [String] {
        await scan(scanner).found.flatMap { $0.parts.map { String($0.path.dropFirst(home.path.count + 1)) } }.sorted()
    }

    /// A small JavaScript project.
    private func site(_ folder: String) throws {
        try home.file(folder + "/package.json")
        try home.file(folder + "/node_modules/a/index.js")
    }

    private static let commit = "add -A && git commit -qm x"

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

    @Test(arguments: ["src/index.js", "node_modules/new/index.js", "node_modules/a/index.js", "node_modules/a/lib/deep/x.js",
                      ".git/index", ".git/FETCH_HEAD", "a/b/c/d/e/f/g/h/deep.js", ".storybook/main.js"])
    func anyRecentChangeMeansTheProjectIsInUse(_ changed: String) async throws {
        try site("Code/shop")
        try home.git("Code/shop", "init -q", "add package.json", "commit -qm x")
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
        for file in ["ios/Podfile.lock", "ios/Pods/Manifest.lock", "package.json", "node_modules/a"] { try home.file("Code/app/" + file) }
        try home.git("Code/app", "init -q", "add ios package.json", "commit -qm x")
        try age("Code")
        #expect(await offered() == ["Code/app/node_modules"])
    }

    /// Every way git can write its index. The same project is offered when git ignores the folder, and never when it's saved.
    @Test(arguments: [
        "init -q", "init -q --object-format=sha256", "init -q && git config index.version 4", "init -q && git config core.untrackedCache true",
        "init -q --object-format=sha256 && git config index.version 4",
    ])
    func readsEveryKindOfIndex(_ setup: String) async throws {
        for (name, ignore) in [("saved", ""), ("ignored", "node_modules")] {
            try site("Code/" + name)
            for package in ["a/one", "a/two", "b/one"] { try home.file("Code/\(name)/packages/\(package).js") }
            try Data(ignore.utf8).write(to: URL(fileURLWithPath: home.full("Code/\(name)/.gitignore")))
            try home.git("Code/" + name, setup, Self.commit, "status")
        }
        try age("Code")
        #expect(await offered() == ["Code/ignored/node_modules"])
    }

    @Test(arguments: [
        "update-index --split-index", "update-index --skip-worktree package.json",
        "sparse-checkout init --cone --sparse-index && git sparse-checkout set node_modules",
    ])
    func unusualIndexesNeverHideASavedFolder(_ change: String) async throws {
        try site("Code/p")
        try home.git("Code/p", "init -q", Self.commit, change)
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func aDamagedIndexMeansNothingIsOffered() async throws {
        try site("Code/p")
        try home.git("Code/p", "init -q", "add package.json", "commit -qm x")
        try age("Code")
        #expect(await offered() == ["Code/p/node_modules"])
        let index = URL(fileURLWithPath: home.full("Code/p/.git/index")), good = try Data(contentsOf: index)
        for bad in [Data(), good.prefix(40), good.dropLast(), good + Data([0]), Data("DIRC".utf8) + Data(repeating: 255, count: 80)] {
            try bad.write(to: index)
            try age("Code")
            #expect(await offered().isEmpty, "\(bad.count) of \(good.count) bytes")
        }
        try FileManager.default.removeItem(at: index)
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test(arguments: ["caf\u{e9}", "cafe\u{301}", "a\tb", "日本", "a\"b", "Straße"])
    func unusualNamesAreStillFoundInTheIndex(_ name: String) async throws {
        try site("Code/p/" + name)
        try home.git("Code/p", "init -q", Self.commit)
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func upperAndLowerCaseAreTheSameFolder() async throws {
        try home.file("Code/p/build.gradle")
        try home.file("Code/p/Build/tmp/sign.sh")
        try home.git("Code/p", "init -q", Self.commit)
        for (from, to) in [("Build", "moving"), ("moving", "build")] {
            try FileManager.default.moveItem(atPath: home.full("Code/p/" + from), toPath: home.full("Code/p/" + to))
        }
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func aWorktreeWhoseRepositoryIsGoneIsLeftAlone() async throws {
        try site("Code/main")
        try home.git("Code/main", "init -q", Self.commit, "worktree add -q ../tree -b b")
        try FileManager.default.removeItem(atPath: home.full("Code/main"))
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func aSubmoduleIsNeverOffered() async throws {
        try home.file("lib/tmp/x.sh")
        try home.git("lib", "init -q", Self.commit)
        try home.file("Code/p/build.gradle")
        try home.git("Code/p", "init -q", "-c protocol.file.allow=always submodule add -q '\(home.full("lib"))' build", Self.commit)
        try age("Code")
        #expect(await offered().isEmpty)
        var git = Git() // Git's own list says so too, even without the repository inside.
        #expect(git.mayTrack(home.full("Code/p/build"), home: home.path) && !git.mayTrack(home.full("Code/p/target"), home: home.path))
    }

    @Test func repositoriesFurtherUpCountToo() async throws {
        try site("Documents/repo/packages/a")
        try home.git("Documents/repo", "init -q", Self.commit)
        try age("Documents")
        #expect(await offered(scanner(extra: [home.full("Documents/repo/packages")])).isEmpty)

        // Saved by the outer repository before someone started another one inside it.
        try site("Code/outer/inner")
        try home.git("Code/outer", "init -q", Self.commit)
        try home.git("Code/outer/inner", "init -q", "add package.json", "commit -qm x")
        try age("Code")
        #expect(await offered().isEmpty)

        try site("Code/a")
        try age("Code")
        #expect(await offered() == ["Code/a/node_modules"])
        try home.git("", "init -q", "add Code", "commit -qm x") // Home itself is a repository.
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func someonesOwnWorkInsideAToolFolderKeepsItSafe() async throws {
        try home.file("Code/py/requirements.txt")
        try home.file("Code/py/venv/pyvenv.cfg")
        try age("Code")
        #expect(await offered() == ["Code/py/venv"])
        try home.file("Code/py/venv/src/mylib/mod.py")
        try home.git("Code/py/venv/src/mylib", "init -q", Self.commit)
        for file in ["Cargo.toml", "target/Cargo.toml", "target/src/lib.rs"] { try home.file("Code/rs/" + file) }
        try age("Code")
        #expect(await offered().isEmpty)
        try home.file("Code/rs/target/CACHEDIR.TAG")
        try age("Code")
        #expect(await offered() == ["Code/rs/target"])
    }

    @Test func aRepositoryWithManyPackagesIsOneItem() async throws {
        try home.file("Code/mono/.gitignore")
        for file in ["package.json", "yarn.lock", "node_modules/a", "apps/web/package.json", "apps/web/node_modules/a",
                     "apps/api/Cargo.toml", "apps/api/target/CACHEDIR.TAG"] { try home.file("Code/mono/" + file) }
        try home.git("Code/mono", "init -q", "add package.json", "commit -qm x")
        try age("Code/mono", days: 100)
        let found = await scan().found
        #expect(found.count == 1 && found[0].parts.count == 3)
        #expect(found[0].ifRemoved.contains("`yarn install` and `cargo build` in apps/api"), "\(found[0].ifRemoved)")
    }

    @Test(arguments: ["packages/inner", ".worktrees/inner"])
    func aChangeInOneRepositoryCountsForAllOfThem(_ inner: String) async throws {
        for project in ["Code/outer/" + inner, "Code/outer", "Code/other"] {
            try site(project)
            try home.git(project, "init -q", "add package.json", "commit -qm x")
        }
        try age("Code")
        let before = Set(await scan().found.map(\.name))
        #expect(before.isSuperset(of: ["outer", "other"]) && before.contains("inner") == !inner.hasPrefix(".")) // Nothing in a hidden folder is offered.
        try home.file("Code/outer/\(inner)/src/new.js")
        #expect(await scan().found.map(\.name) == ["other"])
    }

    @Test func theNearestLockFileDecidesTheCommand() async throws {
        try site("Code/m/examples/foo")
        for file in ["package.json", "pnpm-lock.yaml", "examples/foo/package-lock.json"] { try home.file("Code/m/" + file) }
        try age("Code")
        let text = try #require(await scan().found.first).ifRemoved
        #expect(text.contains("`npm install` in examples/foo") && !text.contains("pnpm"), "\(text)")
        try FileManager.default.removeItem(atPath: home.full("Code/m/examples/foo/package-lock.json"))
        try FileManager.default.removeItem(atPath: home.full("Code/m/pnpm-lock.yaml"))
        let without = try #require(await scan().found.first).ifRemoved
        #expect(without.contains("won't run until") && without.contains("no lock file"), "\(without)")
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

    // MARK: Checking again

    private func ready(_ findings: [Finding], _ running: Running = Running()) async -> Scanners.Ready {
        let apps = AppScanner(home: home.url, applications: home.full("AllApps"), systemApplications: home.full("SystemApps"), copies: { _ in [] })
        return await Scanners(caches: Scanner(home: home.url, rules: []), projects: scanner(), apps: apps).ready(findings) { running }
    }

    @Test func anUnchangedProjectPassesTheSecondCheck() async throws {
        try site("Code/shop")
        try site("Code/mono/packages/a")
        try home.git("Code/mono", "init -q", "add packages/a/package.json", "commit -qm x")
        try age("Code")
        let found = await scan().found
        let ready = await ready(found)
        #expect(found.count == 2 && ready.findings == found && ready.problems.isEmpty)
    }

    @Test func aProjectThatChangedAfterTheScanIsLeftAlone() async throws {
        let changes: [(String, () throws -> Void)] = [
            ("edited", { try home.file("Code/p/src/today.rs") }),
            ("real work, saved in git", {
                try FileManager.default.removeItem(atPath: home.full("Code/p/target"))
                try home.file("Code/p/target/src/work.rs")
                try home.git("Code/p", "add -A", "commit -qm y")
                try age("Code")
            }),
            ("no longer proven", {
                try FileManager.default.removeItem(atPath: home.full("Code/p/Cargo.toml"))
                try age("Code")
            }),
            ("gone", { try FileManager.default.removeItem(atPath: home.full("Code/p")) }),
        ]
        for (name, change) in changes {
            try? FileManager.default.removeItem(atPath: home.full("Code"))
            try home.file("Code/p/Cargo.toml")
            try home.file("Code/p/target/CACHEDIR.TAG")
            try home.git("Code/p", "init -q", "add Cargo.toml", "commit -qm x")
            try age("Code")
            let found = await scan().found
            #expect(found.count == 1)
            try change()
            let ready = await ready(found)
            #expect(ready.findings.isEmpty && ready.problems.count == 1, "\(name)")
        }
    }

    @Test func onlyWhatWasShownIsMoved() async throws {
        try site("Code/shop")
        try age("Code")
        let found = await scan().found
        try home.file("Code/shop/.next/build")
        try age("Code")
        #expect(await ready(found).findings.first?.parts.map(\.path) == [home.full("Code/shop/node_modules")])
        let busy = Running(workingFolders: [.init(path: home.full("Code/shop"), program: "node")])
        #expect(await ready(found, busy).use[found[0].id]?.blockedBy == ["node"])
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
