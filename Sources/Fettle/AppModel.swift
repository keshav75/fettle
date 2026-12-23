import FettleCore
import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Page: Hashable { case clean, projects, apps, history }

    var page = Page.clean {
        didSet { if let board, !board.hasScanned, !isDemo { scan(board) } }
    }
    let clean = Board(.cache)
    let projects = Board(.project)
    let apps = Board(.app)
    private var boards: [Board] { [clean, projects, apps] }
    /// The results on the current page.
    var board: Board? {
        switch page {
        case .clean: clean
        case .projects: projects
        case .apps: apps
        case .history: nil
        }
    }

    var isWorking = false
    var cleanups: [Cleanup] = []
    var problems: [Problem] = []
    var notes: [String] = []

    var freeBytes: Int64 = 0
    var diskBytes: Int64 = 0

    /// Folders someone asked Fettle to search for projects, as well as the usual ones.
    private(set) var addedFolders: [String] {
        didSet { UserDefaults.standard.set(addedFolders, forKey: Self.addedFoldersKey) }
    }
    private static let addedFoldersKey = "projectFolders"

    private let scanner: FettleCore.Scanner
    private var projectScanner: ProjectScanner
    private let appScanner: AppScanner
    private let cleaner: Cleaner

    /// Showing made-up results. Nothing may be moved, and the cleaner points at an empty temporary folder
    /// so it couldn't be even if this were ignored.
    let isDemo: Bool

    init(isDemo: Bool = false) {
        self.isDemo = isDemo
        let home = isDemo ? FileManager.default.temporaryDirectory.appendingPathComponent("fettle-demo-\(UUID().uuidString)")
            : FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support/Fettle")
        let added = isDemo ? [] : UserDefaults.standard.stringArray(forKey: Self.addedFoldersKey) ?? []
        addedFolders = added
        scanner = FettleCore.Scanner(home: home, rules: (try? RuleCatalog.load()) ?? [])
        projectScanner = ProjectScanner(home: home, kinds: (try? ProjectKind.load()) ?? [], extraFolders: added)
        appScanner = AppScanner(home: home)
        cleaner = Cleaner(home: home, trashCan: SystemTrash(home: home),
                          historyFile: support.appendingPathComponent("history.json"))
    }

    func latestCleanup(_ board: Board) -> Cleanup? { cleanups.first { $0.id == board.latest && $0.canPutAllBack } }

    // MARK: Scan

    func start() async {
        cleanups = await cleaner.history()
        if let problem = await cleaner.check() { problems = [problem] }
        scan(clean)
        await followOpenApps()
    }

    /// Keeps the "In use" labels right as apps are opened and quit, without a new scan.
    private func followOpenApps() async {
        let center = NSWorkspace.shared.notificationCenter
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                let active = NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification)
                for await _ in active.map({ _ in () }) { await self?.updateHistory() }
            }
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                group.addTask { [weak self] in
                    for await _ in center.notifications(named: name).map({ _ in () }) { await self?.updateUse() }
                }
            }
        }
    }

    private func use(of id: Finding.ID, in place: Place, paths: [String], running: Running) -> Use {
        switch place {
        case .cache: scanner.use(of: id, paths: paths, running: running)
        case .project: projectScanner.use(of: id, running: running)
        case .app: appScanner.use(of: id, running: running)
        }
    }

    private func updateUse() async {
        let running = await Running.now()
        for board in boards {
            for index in board.findings.indices {
                let finding = board.findings[index]
                let use = use(of: finding.id, in: finding.place, paths: finding.parts.map(\.path), running: running)
                board.findings[index].blockedBy = use.blockedBy
                if !use.blockedBy.isEmpty { board.selected.remove(finding.id) }
            }
        }
    }

    /// Notices when the Trash was emptied, or an app was removed, in Finder.
    private func updateHistory() async {
        guard !isWorking else { return }
        cleanups = await cleaner.history()
        if !apps.isScanning { apps.findings = apps.findings.compactMap(appScanner.refreshed) }
    }

    func scan(_ board: Board) {
        board.reset()
        updateDisk()
        board.scanTask = Task {
            let running = await Running.now()
            guard !Task.isCancelled else { return }
            let events = switch board.place {
            case .cache: scanner.scan(running: running)
            case .project: projectScanner.scan(running: running)
            case .app: appScanner.scan(running: running)
            }
            for await event in events {
                guard !Task.isCancelled else { return }
                switch event {
                case .started(let count): board.total = count
                case .recent(let count): board.recent = count
                case .measured(let finding):
                    board.measured += 1
                    if let finding { board.add(finding) }
                }
            }
            guard !Task.isCancelled else { return }
            board.isScanning = false
            await updateUse()
            if board.focused == nil { board.focused = board.findings.first?.id }
        }
    }

    private func updateDisk() {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        let values = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: keys)
        freeBytes = values?.volumeAvailableCapacityForImportantUsage ?? 0
        diskBytes = Int64(values?.volumeTotalCapacity ?? 0)
    }

    // MARK: Folders to search for projects

    func addFolder() {
        guard !stopForDemo() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Search Here"
        panel.message = "Choose a folder with projects in it, such as Documents."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        guard let path = projectScanner.searchable(folder.path) else {
            problems = [Problem(name: folder.lastPathComponent, reason: "Fettle can only look for projects inside your home folder, and not in Library or your media folders.")]
            return
        }
        if !addedFolders.contains(path) { setFolders(addedFolders + [path]) }
    }

    func removeFolder(_ path: String) { setFolders(addedFolders.filter { $0 != path }) }

    private func setFolders(_ folders: [String]) {
        addedFolders = folders
        projectScanner.extraFolders = folders
        scan(projects)
    }

    // MARK: Act

    func moveToTrash(_ board: Board) async {
        let chosen = board.selection
        guard !chosen.isEmpty, !isWorking, !board.isScanning, !stopForDemo() else { return }
        isWorking = true
        defer { isWorking = false }
        let running = await Running.now()
        var uses: [Finding.ID: Use] = [:]
        for finding in chosen {
            uses[finding.id] = use(of: finding.id, in: finding.place, paths: finding.parts.map(\.path), running: running)
        }
        let report = await cleaner.moveToTrash(chosen, use: uses)
        cleanups = await cleaner.history()
        board.latest = report.cleanup?.id
        problems = report.problems

        let moved = Set(report.cleanup?.items.map(\.originalPath) ?? [])
        board.before = board.findings
        board.keep(Self.paths(board.findings).subtracting(moved), of: board.findings)
        board.selected = []
        await updateUse()
        updateDisk()
    }

    private static func paths(_ findings: [Finding]) -> Set<String> { Set(findings.flatMap { $0.parts.map(\.path) }) }

    func putBack(_ cleanup: Cleanup.ID, item: TrashedItem.ID? = nil) async {
        await change {
            let running = await Running.now()
            let items = self.cleanups.first { $0.id == cleanup }?.items ?? []
            var uses: [Finding.ID: Use] = [:]
            for (id, group) in Dictionary(grouping: items, by: \.findingID) {
                uses[id] = self.use(of: id, in: group[0].place ?? .cache, paths: group.map(\.originalPath), running: running)
            }
            return await self.cleaner.putBack(cleanup: cleanup, item: item, use: uses)
        }
        let back = cleanups.first { $0.id == cleanup }?.items.filter { $0.state == .putBack }.map(\.originalPath) ?? []
        for board in boards where board.latest == cleanup {
            board.keep(Self.paths(board.findings).union(back), of: board.before)
            await updateUse()
        }
    }

    func deleteForGood(_ cleanup: Cleanup.ID, item: TrashedItem.ID? = nil) async {
        await change { await self.cleaner.deleteForGood(cleanup: cleanup, item: item) }
    }

    private func stopForDemo() -> Bool {
        if isDemo { problems = [Problem(name: "Demo", reason: "These results are made up, so there's nothing to move.")] }
        return isDemo
    }

    private func change(_ action: () async -> Report) async {
        guard !isWorking, !stopForDemo() else { return }
        isWorking = true
        let report = await action()
        problems = report.problems
        notes = report.notes
        cleanups = await cleaner.history()
        updateDisk()
        isWorking = false
    }
}
