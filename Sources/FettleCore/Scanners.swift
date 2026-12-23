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

    public struct Ready: Sendable {
        public var findings: [Finding] = []
        public var use: [Finding.ID: Use] = [:]
        public var problems: [Problem] = []
    }

    /// Checks everything again right before it's moved, because a list can be hours old. Projects and apps are
    /// found again from scratch, and only what both scans agree on goes ahead.
    ///
    /// `running` is asked twice: that search can take a while, and someone may open an app in the meantime.
    public func ready(_ chosen: [Finding], withData: Set<Finding.ID> = [], running: @Sendable () async -> Running) async -> Ready {
        let before = await running()
        let fresh = await withTaskGroup(of: (Int, Finding?).self) { group in
            var waiting = Array(chosen.enumerated())[...], results: [Int: Finding] = [:]
            func addNext() {
                guard let (index, finding) = waiting.popFirst() else { return }
                group.addTask { (index, rechecked(finding, running: before)) }
            }
            for _ in 0..<4 { addNext() }
            while let (index, finding) = await group.next() {
                results[index] = finding
                addNext()
            }
            return results
        }
        let now = await running()
        var ready = Ready()
        for (index, finding) in chosen.enumerated() {
            guard let fresh = fresh[index] else {
                ready.problems.append(Problem(name: finding.name, reason: "It has changed since the scan, so Fettle left it alone. Scan again to see what's there now."))
                continue
            }
            let final = withData.contains(finding.id) ? fresh.withData() : fresh
            ready.use[finding.id] = use(of: fresh, running: now)
            ready.findings.append(final)
        }
        return ready
    }

    private func rechecked(_ finding: Finding, running: Running) -> Finding? {
        switch finding.place {
        case .cache: finding
        case .project: projects.rechecked(finding, running: running)
        case .app: apps.rechecked(finding, running: running)
        }
    }
}
