#if DEBUG
import AppKit
import FettleCore

/// Checks the real Trash from inside a packaged app, where macOS applies its privacy rules to Fettle itself.
/// Only touches a dummy folder it makes. Run with `scripts/selftest.sh`.
enum SelfTest {
    static var folder: String? { ProcessInfo.processInfo.environment["FETTLE_SELFTEST"] }

    static func run(in folder: String) async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dummy = home.appendingPathComponent("Library/Caches/fettle-selftest-dummy")
        let cleaner = Cleaner(home: home, trashCan: SystemTrash(home: home),
                              historyFile: URL(fileURLWithPath: folder + "/history.json"))
        let finding = Finding(id: "test", name: "Dummy", consequence: .rebuilds, what: "", ifRemoved: "",
                              parts: [.init(path: dummy.path, bytes: 1)])
        func there() -> Bool { FileManager.default.fileExists(atPath: dummy.appendingPathComponent("file").path) }
        func say(_ line: String) {
            let log = folder + "/log.txt"
            let old = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
            try? (old + line + "\n").write(toFile: log, atomically: true, encoding: .utf8)
        }

        if let earlier = await cleaner.history().first {
            say("after reopening, state: \(earlier.items[0].state.rawValue)")
            let back = await cleaner.putBack(cleanup: earlier.id)
            say("put back: \(there() ? "ok" : "FAILED") \(back.problems.map(\.reason))")
            let again = await cleaner.moveToTrash([finding])
            guard let second = again.cleanup else { return say("second move: FAILED \(again.problems.map(\.reason))") }
            let deleted = await cleaner.deleteForGood(cleanup: second.id)
            say("deleted for good: \(deleted.cleanup?.items[0].state == .deleted ? "ok" : "FAILED") \(deleted.problems.map(\.reason))")
        } else {
            try? FileManager.default.createDirectory(at: dummy, withIntermediateDirectories: true)
            try? Data([1]).write(to: dummy.appendingPathComponent("file"))
            let moved = await cleaner.moveToTrash([finding])
            say("moved to Trash: \(moved.cleanup != nil && !there() ? "ok" : "FAILED") \(moved.problems.map(\.reason))")
        }
    }
}
#endif
