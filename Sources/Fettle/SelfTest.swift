#if DEBUG
import AppKit
import FettleCore

/// Checks the real Trash from inside a packaged app, where macOS applies its privacy rules to Fettle itself.
/// Only touches a dummy cache, project and app that it makes. Run with `scripts/selftest.sh`.
enum SelfTest {
    static var folder: String? { ProcessInfo.processInfo.environment["FETTLE_SELFTEST"] }

    static func run(in folder: String) async {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let places: [(place: Place, path: String)] = [
            (.cache, "Library/Caches/fettle-selftest-dummy"), (.project, "fettle-selftest-project/node_modules"),
            (.app, "Applications/Fettle Self Test Dummy.app"),
        ]
        let dummies = places.map { (place: $0.place, path: home.appendingPathComponent($0.path).path) }
        let findings = dummies.map {
            Finding(id: "\($0.place)", place: $0.place, name: "\($0.place)", consequence: .rebuilds, what: "", ifRemoved: "",
                    parts: [.init(path: $0.path, bytes: 1)])
        }
        let cleaner = Cleaner(home: home, trashCan: SystemTrash(home: home),
                              historyFile: URL(fileURLWithPath: folder + "/history.json"))
        func present() -> Int { dummies.count { fm.fileExists(atPath: $0.path + "/file") } }
        func say(_ line: String, _ isRight: Bool, _ report: Report) {
            let log = folder + "/log.txt"
            let old = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
            let problems = report.problems.map { "\($0.name): \($0.reason)" }.joined(separator: " ")
            try? (old + "\(line): \(isRight && problems.isEmpty ? "ok" : "FAILED") \(problems)\n").write(toFile: log, atomically: true, encoding: .utf8)
        }

        if let earlier = await cleaner.history().first {
            let back = await cleaner.putBack(cleanup: earlier.id)
            say("put back after reopening", present() == dummies.count, back)
            let again = await cleaner.moveToTrash(findings)
            say("moved again", present() == 0, again)
            guard let second = again.cleanup else { return }
            let deleted = await cleaner.deleteForGood(cleanup: second.id)
            say("deleted for good", deleted.cleanup?.items.allSatisfy { $0.state == .deleted } == true, deleted)
        } else {
            for dummy in dummies {
                try? fm.createDirectory(atPath: dummy.path, withIntermediateDirectories: true)
                try? Data([1]).write(to: URL(fileURLWithPath: dummy.path + "/file"))
            }
            let made = present() == dummies.count
            let moved = await cleaner.moveToTrash(findings)
            say("moved to Trash", made && present() == 0 && moved.cleanup?.items.count == dummies.count, moved)
        }
    }
}
#endif
