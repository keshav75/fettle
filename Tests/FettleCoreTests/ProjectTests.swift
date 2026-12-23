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
        try home.file(folder + "/node_modules/a/package.json")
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
        try home.file("Code/shop/node_modules/a/package.json")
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
        for file in ["ios/Podfile.lock", "ios/Pods/Manifest.lock", "package.json", "node_modules/a/package.json"] { try home.file("Code/app/" + file) }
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

    @Test(arguments: ["caf\u{e9}", "cafe\u{301}", "a\tb", "日本", "a\"b", "Straße", "\u{301}start"])
    func unusualNamesAreStillFoundInTheIndex(_ name: String) async throws {
        try site("Code/p/" + name)
        try home.git("Code/p", "init -q", Self.commit)
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func aRepositoryThatKeepsItsFilesElsewhereIsRespected() async throws {
        try site("Code/p")
        try home.file("Code/p/meta/x")
        try home.git("Code/p/meta", "init -q", "config core.worktree ../..")
        try home.git("Code/p/meta", "--work-tree=.. add -A ..", "--work-tree=.. commit -qm x")
        try age("Code")
        #expect(await offered().isEmpty)
    }

    /// The repository can come before or after its files in the search, and its settings can be written in many ways.
    @Test(arguments: ["Archive/site", "Repos/site"], ["%", "\"%\"", "%  ; mine", "\"%\" # mine"])
    func aRepositoryInAnotherFolderIsRespected(_ meta: String, _ style: String) async throws {
        for site in ["Code/site", "Code/[shop]/site"] {
            for folder in ["Code", meta] { try? FileManager.default.removeItem(atPath: home.full(folder)) }
            try self.site(site)
            try self.site("Code/other")
            try home.file(meta + "/x")
            try home.git(meta, "init -q", "--work-tree='\(home.full(site))' add -A", "--work-tree='\(home.full(site))' commit -qm x")
            for text in ["\n[core]\n\tworktree = ", "\n[core] worktree="] {
                try home.git(meta, "config --local --unset-all core.worktree || true")
                let config = home.full(meta + "/.git/config"), before = try String(contentsOfFile: config, encoding: .utf8)
                try home.text(meta + "/.git/config", before + text + style.replacingOccurrences(of: "%", with: home.full(site)) + "\n")
                try age("Code")
                try age(meta)
                #expect(await offered() == ["Code/other/node_modules"], "\(site) \(text)")
                try home.text(meta + "/.git/config", before)
            }
        }
    }

    @Test(arguments: ["GIT_DIR=.meta GIT_WORK_TREE=. git", "git --git-dir=.meta --work-tree=."])
    func aRepositoryUnderAnotherNameIsRespected(_ git: String) async throws {
        try site("Code/site")
        try home.git("Code/site", "--version; \(git) init -q; \(git) add node_modules package.json; \(git) commit -qm x")
        try age("Code")
        #expect(await offered().isEmpty)
        try home.git("Code/site", "--version; \(git) rm -rq --cached node_modules; \(git) commit -qm y")
        #expect(await offered().isEmpty) // Used today.
        try age("Code")
        #expect(await offered() == ["Code/site/node_modules"])
    }

    @Test func worktreesOfABareRepositoryCanBeCleaned() async throws {
        try site("src/app")
        try home.git("src/app", "init -q", "add package.json", "commit -qm x")
        try home.file("Code/app/x")
        try home.git("Code/app", "clone -q --bare ../../src/app .bare", "--git-dir=.bare worktree add -q work")
        try home.text("Code/app/.git", "gitdir: ./.bare\n")
        for package in ["a", "b"] { try home.file("Code/app/work/node_modules/\(package)/package.json") }
        try FileManager.default.removeItem(atPath: home.full("src"))
        try age("Code")
        #expect(await offered() == ["Code/app/work/node_modules"])
        try home.git("Code/app/work", "add -f node_modules/a")
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func aSubmoduleThatLostItsRecordsIsLeftAlone() async throws {
        try site("lib")
        try home.git("lib", "init -q", Self.commit)
        try home.file("Code/p/package.json")
        try home.git("Code/p", "init -q", "-c protocol.file.allow=always submodule add -q '\(home.full("lib"))' lib", Self.commit)
        try FileManager.default.removeItem(atPath: home.full("Code/p/lib/.git"))
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func aHugeMadeUpIndexIsRefusedQuickly() throws {
        // Every name repeats the one before and adds 64 letters, so a small file would unfold into gigabytes.
        try home.file("Code/p/.git/HEAD")
        let count = 60_000
        var data = Data("DIRC".utf8) + Data([0, 0, 0, 4]) + withUnsafeBytes(of: UInt32(count).bigEndian) { Data($0) }
        let entry = Data(count: 62) + Data([0]) + Data(repeating: 97, count: 64) + Data([0])
        for _ in 0..<count { data += entry }
        try (data + Data(count: 20)).write(to: URL(fileURLWithPath: home.full("Code/p/.git/index")))
        var git = Git()
        let start = Date()
        let mayTrack = git.mayTrack(home.full("Code/p/build"), home: home.path)
        #expect(mayTrack)
        #expect(Date().timeIntervalSince(start) < 2)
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

    /// A file next to a folder, the folder, what its tool puts there, and what it wouldn't.
    private static let strangers: [(String, String, [String], [String])] = [
        ("requirements.txt", "venv", ["pyvenv.cfg", "bin/python", "lib/python3.12/site-packages/a.py", ".gitignore"], ["app.py", "data/survey.csv", ".env", "src/lib/mod.py"]),
        ("uv.lock", ".venv", ["pyvenv.cfg", "bin/python", "share/man/a"], ["notes.md"]),
        ("Cargo.toml", "target", ["CACHEDIR.TAG", "debug/a", "aarch64-apple-darwin/release/a", "s390x-unknown-linux-gnu/release/a", "release-lto/.fingerprint/a", "wheels/a.whl"], ["src/lib.rs", "Cargo.toml", "my-own-code/a"]),
        ("pom.xml", "target", ["maven-status/a", "classes/a", "app-1.0.jar", "site/a", "dependency/a.jar", "quarkus-app/a"], ["notes.txt", "drafts/a"]),
        ("build.gradle", "build", ["tmp/compileJava/a", "libs/app.jar", "outputs/a", "resolvedMainClassName", "kspCaches/a"], ["release-notes.md", "sign/keys.txt", "bin/deploy.sh"]),
        ("ios/Podfile.lock", "ios/Pods", ["Manifest.lock", "Alamofire/a", "Firebase/a", "Pods.xcodeproj/a", "Target Support Files/a", ".project_cache/a", "hermes-engine-artifacts/a"], ["patch.diff", "MyKit/Sources/Work.swift", "notes/todo.md"]),
        ("package.json", "node_modules", ["a/package.json", "@types/node/package.json", ".bin/a", ".package-lock.json", ".pnpm/a/b", "@types/.node-Xy12/a"], ["mine.js", "mylib/index.js", "@me/lib/index.js", "my-models/package.json", "@types/mine/package.json", "@types/notes.md"]),
    ]

    /// Each folder is offered until it has something in it that its tool wouldn't put there.
    @Test(arguments: strangers)
    func filesTheToolDidNotMakeKeepAFolderSafe(_ beside: String, _ folder: String, _ made: [String], _ own: [String]) async throws {
        for file in own {
            try? FileManager.default.removeItem(atPath: home.full("Code"))
            for name in ["package.json", beside] + made.map({ folder + "/" + $0 }) { try home.file("Code/p/" + name) }
            if folder == "node_modules" {
                try home.text("Code/p/node_modules/.package-lock.json", #"{"packages": {"node_modules/a": {}, "node_modules/@types/node": {}, "node_modules/a/node_modules/mylib": {}}}"#)
                try FileManager.default.createSymbolicLink(atPath: home.full("Code/p/node_modules/linked"), withDestinationPath: "/tmp") // Kept elsewhere.
            } else if folder == "ios/Pods" {
                try home.text("Code/p/ios/Pods/Manifest.lock", "PODS:\n  - Alamofire (5.0)\n  - \"Firebase/Core (10.0)\":\n    - MyKit (1.0)\n")
            }
            try age("Code")
            #expect(await offered() == ["Code/p/" + folder])
            try home.file("Code/p/\(folder)/\(file)")
            try age("Code")
            #expect(await offered().isEmpty, "\(file)")
        }
    }

    @Test(arguments: [".git/HEAD", ".hg/store/a", ".jj/repo/a", ".svn/wc.db", ".sl/store", ".fslckout", "_FOSSIL_", "_darcs/a", "CVS/Entries", "HEAD"])
    func aRepositoryDeepInsideKeepsAFolderSafe(_ file: String) async throws {
        try home.file("Code/py/requirements.txt")
        try home.file("Code/py/venv/pyvenv.cfg")
        try home.file("Code/py/venv/lib/python3/mylib/mod.py")
        try age("Code")
        #expect(await offered() == ["Code/py/venv"])
        for name in file == "HEAD" ? ["HEAD", "refs/a", "objects/a"] : [file] { try home.file("Code/py/venv/lib/python3/mylib/" + name) }
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test(arguments: [".hg/a", ".jj/a", ".svn/a", ".sl/a", ".fslckout", "_FOSSIL_", "_darcs/a", "CVS/Entries"])
    func recordsFettleCannotReadMeanNothingIsOffered(_ records: String) async throws {
        try site("Code/p/web")
        try home.file("Code/p/\(records)")
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func aFolderWithSomeonesCVsIsNotVersionControl() async throws {
        try site("Code/p")
        try home.file("Code/p/cvs/mine.pdf")
        try age("Code")
        #expect(await offered() == ["Code/p/node_modules"])
    }

    @Test func aBuildFolderWithoutGradlesTracesIsLeftAlone() async throws {
        for file in ["build.gradle", "build/libs/vendor.jar", "build/scripts/deploy.sh", "build/docs/handbook.md", "build/tmp/a"] { try home.file("Code/p/" + file) }
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func anUnreadableListOfPackagesProvesNothing() async throws {
        try site("Code/p")
        try home.text("Code/p/node_modules/.package-lock.json", "{ broken")
        try age("Code")
        #expect(await offered().isEmpty)
    }

    @Test func editsDeepInASavedToolFolderCount() async throws {
        for file in ["package.json", "node_modules/a/package.json", "ios/Podfile.lock", "ios/Pods/Lib/Sources/Core/a.swift"] { try home.file("Code/rn/" + file) }
        try home.text("Code/rn/ios/Pods/Manifest.lock", "PODS:\n  - Lib (1.0)\n")
        try home.git("Code/rn", "init -q", "add package.json ios", "commit -qm x")
        try age("Code")
        let found = await scan().found
        #expect(found.flatMap(\.parts).map(\.path) == [home.full("Code/rn/node_modules")])
        try home.file("Code/rn/ios/Pods/Lib/Sources/Core/a.swift", bytes: 10)
        #expect(await offered().isEmpty)
        #expect(await move(found).cleanup == nil)
    }

    @Test func aToolFolderSharedWithACopyInUseIsLeftAlone() async throws {
        try site("Code/app")
        try home.git("Code/app", "init -q", "add package.json", "commit -qm x", "worktree add -q ../app-fix -b fix")
        try FileManager.default.createSymbolicLink(atPath: home.full("Code/app-fix/node_modules"), withDestinationPath: "../app/node_modules")
        try age("Code")
        let found = await scan().found
        #expect(found.map(\.name) == ["app"] && found[0].ifRemoved.contains("app-fix uses the same files"))
        try home.file("Code/app-fix/today.js")
        #expect(await offered().isEmpty)
    }

    @Test func anAddedFolderInsideARepositoryCanBeCleaned() async throws {
        try home.text("Documents/repo/.gitignore", "node_modules")
        try site("Documents/repo/packages/a")
        try home.git("Documents/repo", "init -q", Self.commit)
        try age("Documents")
        let scanner = scanner(extra: [home.full("Documents/repo/packages")]), found = await scan(scanner).found
        #expect(found.count == 1)
        let report = await move(found, using: scanner)
        #expect(moved(report) == ["Documents/repo/packages/a/node_modules"] && report.problems.isEmpty)
    }

    @Test func aRepositoryWithManyPackagesIsOneItem() async throws {
        try home.file("Code/mono/.gitignore")
        for file in ["package.json", "yarn.lock", "node_modules/a/package.json", "apps/web/package.json", "apps/web/node_modules/a/package.json",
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

    @Test func aFolderOfRepositoriesIsInUseWhenOneOfThemIs() async throws {
        try site("Code/shop") // Not a repository itself.
        for name in ["api", "web"] {
            try site("Code/shop/packages/" + name)
            try home.git("Code/shop/packages/" + name, "init -q", "add package.json", "commit -qm x")
        }
        try age("Code")
        #expect(await scan().found.count == 3)
        try home.file("Code/shop/packages/api/new.js")
        #expect(await scan().found.map(\.name) == ["web"]) // The others may use the outer one, but not each other.
    }

    @Test(arguments: ["sites/example.app/index.html", "Thing.framework/a", "Extra.bundle/deep/a"])
    func changesInFoldersThatLookLikePackagesCount(_ file: String) async throws {
        try site("Code/p")
        try home.file("Code/p/" + file)
        try age("Code")
        #expect(await offered().count == 1)
        try home.file("Code/p/" + file)
        #expect(await offered().isEmpty)
    }

    @Test func theAgeCountsFilesDeepInside() async throws {
        try site("Code/p")
        try home.file("Code/p/node_modules/a/lib/deep/index.js")
        try age("Code", days: 500)
        try age("Code/p/node_modules/a/lib/deep/index.js", days: 40)
        #expect(abs(try #require(await scan().found.first?.changed).timeIntervalSinceNow + 40 * 86_400) < 60)
    }

    @Test(arguments: [
        ("web/package.json", "web/node_modules/a/package.json", "`npm install` in web"),
        ("npm-shrinkwrap.json", "node_modules/a/package.json", "`npm install`."),
        ("pdm.lock", ".venv/pyvenv.cfg", "`pdm install`"),
        ("pubspec.yaml", ".dart_tool/a", "`dart pub get`"),
    ])
    func saysTheRightCommand(_ file: String, _ folder: String, _ command: String) async throws {
        for name in ["package.json", file, folder] { try home.file("Code/p/" + name) }
        try home.git("Code/p", "init -q", "add package.json", "commit -qm x")
        try age("Code")
        let text = try #require(await scan().found.first).ifRemoved
        #expect(text.contains(command) && text.contains("no lock file") == file.hasPrefix("web"), "\(text)")
        if file == "pubspec.yaml" {
            try Data("dependencies:\n  flutter:\n    sdk: flutter\n".utf8).write(to: URL(fileURLWithPath: home.full("Code/p/" + file)))
            try age("Code")
            #expect(await scan().found.first?.ifRemoved.contains("`flutter pub get`") == true)
        }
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
        try home.file("Documents/site/node_modules/a/package.json")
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
        try home.file("Code/shop/node_modules/a/package.json")
        try age("Code/shop", days: 100)
        let shop = home.full("Code/shop")
        let running = Running(workingFolders: [.init(path: shop, program: "node"), .init(path: shop, program: "zsh"),
                                               .init(path: shop + "-2", program: "ruby")])
        #expect(await scan(running: running).found.first?.blockedBy == ["node"])
        #expect(scanner().use(of: "project/" + shop, running: running).blockedBy == ["node"])
    }

    // MARK: Checking again

    private func move(_ findings: [Finding], using projects: ProjectScanner? = nil, _ running: @escaping @Sendable () async -> Running = { Running() }) async -> Report {
        let apps = AppScanner(home: home.url, applications: home.full("AllApps"), systemApplications: home.full("SystemApps"), copies: { _ in [] })
        return await Scanners(caches: Scanner(home: home.url, rules: []), projects: projects ?? scanner(), apps: apps)
            .moveToTrash(findings, using: home.cleaner(), running: running)
    }

    private func moved(_ report: Report) -> [String] { (report.cleanup?.items ?? []).map { String($0.originalPath.dropFirst(home.path.count + 1)) }.sorted() }

    @Test func unchangedProjectsAreMovedTogetherAndComeBack() async throws {
        for name in ["a", "b", "c", "d", "e", "f"] { try site("Code/" + name) }
        try site("Code/mono/packages/a")
        try home.git("Code/mono", "init -q", "add packages/a/package.json", "commit -qm x")
        try age("Code")
        let report = await move(await scan().found)
        expectNoProblems(report)
        #expect(moved(report).count == 7 && home.trashed.count == 7)
        let cleaner = home.cleaner()
        #expect(await cleaner.history().count == 1) // One cleanup, so one press puts it all back.
        expectNoProblems(await cleaner.putBack(cleanup: try #require(report.cleanup).id))
        #expect(await scan().found.count == 7)
    }

    @Test func aProjectThatChangedAfterTheScanIsLeftAlone() async throws {
        let changes: [(String, () throws -> Void)] = [
            ("edited", { try home.file("Code/p/src/today.rs") }),
            ("own work, saved in git", {
                try home.file("Code/p/target/debug/work.rs")
                try home.git("Code/p", "add -A", "commit -qm y")
                try age("Code")
            }),
            ("own work, not saved", {
                try home.file("Code/p/target/work.rs")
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
            let report = await move(found)
            #expect(report.cleanup == nil && report.problems.count == 1 && home.trashed.isEmpty, "\(name)")
        }
    }

    @Test func onlyWhatWasShownIsMovedAndTheRestIsExplained() async throws {
        try site("Code/shop")
        try home.file("Code/shop/.next/build")
        try age("Code")
        let found = await scan().found
        try home.file("Code/shop/.turbo/new") // Wasn't on screen.
        try home.file("Code/shop/node_modules/mine.js") // Now someone's own file is in here.
        try age("Code")
        let report = await move(found)
        #expect(moved(report) == ["Code/shop/.next"])
        #expect(report.problems.count == 1 && report.problems[0].reason.hasPrefix("Part of it has changed"))
    }

    @Test func aProjectInUseGetsOneReasonNotTwo() async throws {
        for name in ["a", "b"] {
            try site("Code/" + name)
            try home.file("Code/\(name)/.next/x")
        }
        try age("Code")
        let found = await scan().found
        try home.file("Code/b/node_modules/mine.js")
        try age("Code/b")
        let busy = Running(workingFolders: [.init(path: home.full("Code/b"), program: "node")])
        let report = await move(found) { busy }
        #expect(moved(report).count == 2 && report.problems.map(\.name) == ["b"])
    }

    @Test func aProgramStartedDuringTheCheckStopsTheMove() async throws {
        try site("Code/shop")
        try age("Code")
        let busy = Running(workingFolders: [.init(path: home.full("Code/shop"), program: "node")])
        actor Calls { var count = 0; func next() -> Int { count += 1; return count } }
        let calls = Calls()
        let report = await move(await scan().found) { await calls.next() == 1 ? Running() : busy }
        #expect(report.cleanup == nil && report.problems.count == 1 && home.exists("Code/shop/node_modules"))
    }

    @Test func eachProjectIsCheckedRightBeforeItsOwnMove() async throws {
        // More than are checked at once, so the last ones wait. An edit in the meantime has to be noticed.
        for n in 0..<12 { try site("Code/p\(n)") }
        try age("Code")
        let found = await scan().found
        let last = String(try #require(found.last).id.dropFirst("project/".count))
        actor Calls { var count = 0; func next() -> Int { count += 1; return count } }
        let calls = Calls()
        let report = await move(found) {
            if await calls.next() == 2 { FileManager.default.createFile(atPath: last + "/today.js", contents: Data([1])) }
            return Running()
        }
        #expect(moved(report).count == 11 && report.problems.map(\.name) == [(last as NSString).lastPathComponent])
    }

    // MARK: Moving

    @Test func movesAndPutsBackWithoutTouchingTheCode() async throws {
        try home.file("Code/shop/package.json")
        try home.file("Code/shop/node_modules/a/package.json")
        try age("Code/shop", days: 100)
        let cleaner = home.cleaner()
        let cleanup = try #require(await cleaner.moveToTrash(await scan().found).cleanup)
        #expect(!home.exists("Code/shop/node_modules") && home.exists("Code/shop/package.json"))
        #expect(await cleaner.putBack(cleanup: cleanup.id).problems.isEmpty)
        #expect(home.exists("Code/shop/node_modules/a/package.json"))
        #expect(await scan().found.count == 1) // Going to the Trash and back doesn't count as using it.
    }

    @Test func doesNotRecreateAProjectThatIsGone() async throws {
        try home.file("Code/shop/package.json")
        try home.file("Code/shop/node_modules/a/package.json")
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
