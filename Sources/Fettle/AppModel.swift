import FettleCore
import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Page: Hashable { case clean, history }

    var page = Page.clean
    var findings: [Finding] = []
    var selected: Set<Finding.ID> = []
    var focused: Finding.ID?

    var isScanning = false
    var measured = 0
    var total = 0

    var isWorking = false
    var cleanups: [Cleanup] = []
    /// The cleanup that was just made, shown at the bottom until the next scan.
    var latest: Cleanup.ID?
    var problems: [Problem] = []
    var notes: [String] = []

    var freeBytes: Int64 = 0
    var diskBytes: Int64 = 0

    private let scanner: FettleCore.Scanner
    private let cleaner: Cleaner
    private var scanTask: Task<Void, Never>?

    /// Showing made-up results. Nothing may be moved, and the cleaner points at an empty temporary folder
    /// so it couldn't be even if this were ignored.
    let isDemo: Bool

    init(isDemo: Bool = false) {
        self.isDemo = isDemo
        let home = isDemo ? FileManager.default.temporaryDirectory.appendingPathComponent("fettle-demo-\(UUID().uuidString)")
            : FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support/Fettle")
        scanner = FettleCore.Scanner(home: home, rules: (try? RuleCatalog.load()) ?? [])
        cleaner = Cleaner(home: home, trashCan: SystemTrash(home: home),
                          historyFile: support.appendingPathComponent("history.json"))
    }

    // MARK: What the views read

    var totalBytes: Int64 { findings.reduce(0) { $0 + $1.bytes } }
    var selection: [Finding] { findings.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selection.reduce(0) { $0 + $1.bytes } }
    var focusedFinding: Finding? { findings.first { $0.id == focused } }
    var latestCleanup: Cleanup? { cleanups.first { $0.id == latest && $0.canPutAllBack } }
    func group(_ consequence: Consequence) -> [Finding] { findings.filter { $0.consequence == consequence } }

    // MARK: Scan

    func start() async {
        cleanups = await cleaner.history()
        if let problem = await cleaner.check() { problems = [problem] }
        scan()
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

    private func updateUse() async {
        let running = await Running.now()
        for index in findings.indices {
            let finding = findings[index]
            findings[index].blockedBy = scanner.use(of: finding.id, paths: finding.parts.map(\.path), running: running).blockedBy
            if !findings[index].blockedBy.isEmpty { selected.remove(finding.id) }
        }
    }

    /// Notices when the Trash was emptied in Finder.
    private func updateHistory() async {
        guard !isWorking else { return }
        cleanups = await cleaner.history()
    }

    func scan() {
        scanTask?.cancel()
        findings = []
        selected = []
        focused = nil
        latest = nil
        measured = 0
        total = 0
        isScanning = true
        updateDisk()
        scanTask = Task {
            let running = await Running.now()
            guard !Task.isCancelled else { return }
            for await event in scanner.scan(running: running) {
                guard !Task.isCancelled else { return }
                switch event {
                case .started(let count): total = count
                case .measured(let finding):
                    measured += 1
                    if let finding { add(finding) }
                }
            }
            guard !Task.isCancelled else { return }
            isScanning = false
            await updateUse()
            if focused == nil { focused = findings.first?.id }
        }
    }

    private func add(_ finding: Finding) {
        findings.append(finding)
        findings.sort { ($0.consequence, $1.bytes, $0.id) < ($1.consequence, $0.bytes, $1.id) }
        if finding.consequence == .rebuilds, finding.blockedBy.isEmpty { selected.insert(finding.id) }
    }

    private func updateDisk() {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        let values = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: keys)
        freeBytes = values?.volumeAvailableCapacityForImportantUsage ?? 0
        diskBytes = Int64(values?.volumeTotalCapacity ?? 0)
    }

    // MARK: Select

    func toggle(_ finding: Finding) {
        guard finding.blockedBy.isEmpty else { return }
        if selected.remove(finding.id) == nil { selected.insert(finding.id) }
    }

    func isAllSelected(_ consequence: Consequence) -> Bool {
        let available = group(consequence).filter(\.blockedBy.isEmpty)
        return !available.isEmpty && available.allSatisfy { selected.contains($0.id) }
    }

    func setAll(_ consequence: Consequence, _ on: Bool) {
        let ids = group(consequence).filter(\.blockedBy.isEmpty).map(\.id)
        if on { selected.formUnion(ids) } else { selected.subtract(ids) }
    }

    // MARK: Act

    func moveToTrash() async {
        let chosen = selection
        guard !chosen.isEmpty, !isWorking, !isScanning, !stopForDemo() else { return }
        isWorking = true
        defer { isWorking = false }
        let running = await Running.now()
        var use: [Finding.ID: Use] = [:]
        for finding in chosen { use[finding.id] = scanner.use(of: finding.id, paths: finding.parts.map(\.path), running: running) }
        let report = await cleaner.moveToTrash(chosen, use: use)
        cleanups = await cleaner.history()
        latest = report.cleanup?.id
        problems = report.problems

        let moved = Set(report.cleanup?.items.map(\.originalPath) ?? [])
        withAnimation(.snappy) { findings = findings.compactMap { $0.without(moved) } }
        selected = []
        await updateUse()
        if focusedFinding == nil { focused = findings.first?.id }
        updateDisk()
    }

    func putBack(_ cleanup: Cleanup.ID, item: TrashedItem.ID? = nil) async {
        await change {
            let running = await Running.now()
            let items = self.cleanups.first { $0.id == cleanup }?.items ?? []
            var use: [Finding.ID: Use] = [:]
            for (id, group) in Dictionary(grouping: items, by: \.findingID) {
                use[id] = self.scanner.use(of: id, paths: group.map(\.originalPath), running: running)
            }
            return await self.cleaner.putBack(cleanup: cleanup, item: item, use: use)
        }
        if problems.isEmpty, page == .clean { scan() }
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
