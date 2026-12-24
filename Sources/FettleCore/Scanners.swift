import Foundation

/// The three kinds of scan, and the last check before anything they found is moved.
public struct Scanners: Sendable {
    public let caches: Scanner
    public var projects: ProjectScanner
    public let apps: AppScanner

    public init(caches: Scanner, projects: ProjectScanner, apps: AppScanner) {
        self.caches = caches
        self.projects = projects
        self.apps = apps
    }

    public func scan(_ place: Place, running: Running) -> AsyncStream<ScanEvent> {
        switch place {
        case .cache: caches.scan(running: running)
        case .project: projects.scan(running: running)
        case .app: apps.scan(running: running)
        }
    }

    public func use(of id: Finding.ID, in place: Place, paths: [String], running: Running) -> Use {
        switch place {
        case .cache: caches.use(of: id, paths: paths, running: running)
        case .project: projects.use(of: id, running: running)
        case .app: apps.use(of: id, paths: paths, running: running)
        }
    }

    public func use(of finding: Finding, running: Running) -> Use {
        finding.place == .app ? apps.use(of: finding, running: running)
            : use(of: finding.id, in: finding.place, paths: finding.parts.map(\.path), running: running)
    }

    /// Moves what someone chose. Every item is found again from scratch right before its own move, because a list
    /// can be hours old, and only what both scans agree on goes.
    public func moveToTrash(_ chosen: [Finding], withData: Set<Finding.ID> = [], using cleaner: Cleaner,
                            running: @escaping @Sendable () async -> Running) async -> Report {
        let id = UUID(), before = await running()
        var report = Report(), problems: [(Int, Problem)] = []
        await withTaskGroup(of: (Int, Report).self) { group in
            var waiting = Array(chosen.enumerated())[...]
            func addNext() {
                guard !report.mustStop, let (index, finding) = waiting.popFirst() else { return }
                group.addTask {
                    (index, await checkAndMove(finding, withData: withData.contains(finding.id), into: id, using: cleaner, before: before, running: running))
                }
            }
            for _ in 0..<4 { addNext() }
            while let (index, one) = await group.next() {
                if !(report.mustStop && one.mustStop) { problems += one.problems.map { (index, $0) } }
                report.mustStop = report.mustStop || one.mustStop
                if let cleanup = one.cleanup, cleanup.items.count >= report.cleanup?.items.count ?? 0 { report.cleanup = cleanup }
                addNext()
            }
        }
        report.problems = problems.sorted { $0.0 < $1.0 }.map(\.1)
        return report
    }

    private func checkAndMove(_ finding: Finding, withData: Bool, into id: Cleanup.ID, using cleaner: Cleaner, before: Running,
                              running: @Sendable () async -> Running) async -> Report {
        guard let fresh = rechecked(finding, running: before) else {
            return Report(problems: [Problem(name: finding.name, reason: "It has changed since the scan, so Fettle left it alone. Scan again to see what's there now.")])
        }
        let final = withData ? fresh.withData() : fresh
        if final.parts.isEmpty {
            return Report(problems: [Problem(name: finding.name, reason: "All that's left is what the app saved for you, and that stays unless you tick its box.")])
        }
        // Asked again, because the check can take a while and someone may have opened an app in the meantime.
        let use = use(of: fresh, running: await running())
        var report = await cleaner.moveToTrash([final], use: [finding.id: use], into: id)
        let going = Set(final.parts.map(\.path)), wanted = finding.parts + (withData ? finding.data : [])
        if report.cleanup?.items.contains(where: { $0.findingID == finding.id }) == true, wanted.contains(where: { !going.contains($0.path) && ProjectScanner.exists($0.path) }) {
            report.problems.append(Problem(name: finding.name, reason: "Part of it has changed since the scan, so Fettle left that part alone. Scan again to see what's there now."))
        }
        return report
    }

    private func rechecked(_ finding: Finding, running: Running) -> Finding? {
        switch finding.place {
        case .cache: finding
        case .project: projects.rechecked(finding, running: running)
        case .app: apps.rechecked(finding, running: running)
        }
    }
}
