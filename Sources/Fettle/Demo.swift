#if DEBUG
import FettleCore
import SwiftUI

/// Made-up results for screenshots, so nobody's real folders end up in the README.
/// `FETTLE_DEMO=1` shows them; adding `FETTLE_SNAPSHOT=<folder>` saves pictures and quits.
@MainActor
enum Demo {
    static var isOn: Bool { ProcessInfo.processInfo.environment["FETTLE_DEMO"] != nil }

    static func run(_ model: AppModel) async -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let folder = environment["FETTLE_SNAPSHOT"]
        guard isOn else {
            if let folder {
                Task { await model.start() } // Keeps following open apps, so it never returns.
                await snapshotWhenScanned(model, folder)
            }
            return folder != nil
        }
        fill(model)
        if let folder { await snapshots(model, folder) }
        return true
    }

    private static func fill(_ model: AppModel) {
        let sizes: [(String, Int64, String?)] = [
            ("xcode-derived-data", 18_400, nil), ("chrome", 2_900, "Google Chrome"), ("app-logs", 210, nil),
            ("vscode", 940, nil), ("go-build", 1_300, nil), ("gradle", 11_200, nil), ("npm", 7_600, nil),
            ("homebrew", 1_900, nil), ("playwright", 1_250, nil), ("app-updates", 2_300, nil), ("spotify", 3_100, nil),
            ("huggingface", 9_800, nil), ("jetbrains", 4_200, nil), ("xcode-device-support", 5_600, nil),
        ]
        let rules = (try? RuleCatalog.load()) ?? []
        model.clean.findings = sizes.compactMap { id, megabytes, open in
            guard let rule = rules.first(where: { $0.id == id }) else { return nil }
            let path = NSHomeDirectory() + rule.paths[0].dropFirst().replacingOccurrences(of: "*", with: "Example")
            return Finding(id: id, name: rule.name, consequence: rule.consequence, what: rule.what,
                           ifRemoved: rule.ifRemoved, parts: [.init(path: path, bytes: megabytes * 1_000_000)],
                           blockedBy: open.map { [$0] } ?? [])
        }.sorted { ($0.consequence, $1.bytes) < ($1.consequence, $0.bytes) }
        model.clean.selected = Set(model.clean.findings.filter { $0.consequence == .rebuilds && $0.blockedBy.isEmpty }.map(\.id))
        model.clean.focused = "xcode-derived-data"
        fillProjects(model.projects)
        model.freeBytes = 38_000_000_000
        model.diskBytes = 494_000_000_000
        let items = model.clean.findings.prefix(4).enumerated().map { index, finding in
            TrashedItem(findingID: finding.id, name: finding.name, originalPath: finding.parts[0].path,
                        bytes: finding.bytes, inode: 0, created: nil, state: index == 3 ? .putBack : .inTrash)
        }
        model.cleanups = [Cleanup(date: Date(timeIntervalSince1970: 1_797_000_000), items: Array(items))]
    }

    private static func fillProjects(_ board: Board) {
        let kinds = (try? ProjectKind.load()) ?? []
        let projects: [(name: String, days: Double, folders: [(String, String, Int64)], restore: String)] = [
            ("portfolio-2023", 800, [("node-modules", "node_modules", 1_140), ("next", ".next", 380)], "`npm install`"),
            ("weather-station", 540, [("rust", "target", 4_700)], "`cargo build`"),
            ("recipe-app", 410, [("cocoapods", "ios/Pods", 1_900), ("node-modules", "node_modules", 890)], "`yarn install` and `pod install` in ios"),
            ("thesis-notebooks", 260, [("python-dot-venv", ".venv", 3_300)], "`uv sync`"),
            ("bakery-site", 220, [("node-modules", "node_modules", 720), ("next", ".next", 210)], "`pnpm install`"),
            ("budget-tracker", 75, [("node-modules", "node_modules", 1_450)], "`bun install`"),
            ("game-jam", 48, [("swift", ".build", 640)], "`swift build`"),
        ]
        board.reset()
        board.isScanning = false
        board.recent = 6
        for project in projects {
            let root = NSHomeDirectory() + "/Projects/" + project.name
            let parts = project.folders.compactMap { id, folder, megabytes in
                kinds.first { $0.id == id }.map { Finding.Part(path: root + "/" + folder, bytes: megabytes * 1_000_000, note: $0.what) }
            }
            board.add(Finding(
                id: "project/" + root, place: .project, name: project.name, consequence: .redownloads,
                what: "Files that tools downloaded or built for this project. Your own code isn't part of this.",
                ifRemoved: "The project won't run until you get these back. To do that, open the project folder in Terminal and run \(project.restore).",
                changed: Date(timeIntervalSinceNow: -project.days * 86_400), parts: parts))
        }
        board.focused = board.findings.first { $0.name == "recipe-app" }?.id
        board.selected = Set(board.findings.filter { $0.name != "weather-station" }.prefix(2).map(\.id))
    }

    private static func snapshots(_ model: AppModel, _ folder: String) async {
        NSApp.activate(ignoringOtherApps: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            model.page = .clean
            await save("\(folder)/clean-\(name).png")
            model.clean.latest = model.cleanups.first?.id
            model.clean.selected = []
            model.clean.focused = "huggingface"
            await save("\(folder)/done-\(name).png")
            model.page = .projects
            await save("\(folder)/projects-\(name).png")
            model.page = .history
            await save("\(folder)/history-\(name).png")
            fill(model)
            model.clean.latest = nil
        }
        NSApp.terminate(nil)
    }

    private static func snapshotWhenScanned(_ model: AppModel, _ folder: String) async {
        try? await Task.sleep(for: .seconds(1))
        let board = ProcessInfo.processInfo.environment["FETTLE_PAGE"] == "projects" ? model.projects : model.clean
        if board === model.projects { model.page = .projects }
        await save("\(folder)/real-scanning.png")
        while board.isScanning { try? await Task.sleep(for: .milliseconds(100)) }
        await save("\(folder)/real-done.png")
        NSApp.terminate(nil)
    }

    private static func save(_ path: String) async {
        try? await Task.sleep(for: .milliseconds(900))
        guard let view = NSApp.windows.first(where: { $0.title == "Fettle" })?.contentView?.superview,
              let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
