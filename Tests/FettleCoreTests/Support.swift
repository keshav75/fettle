import Foundation
import Testing
@testable import FettleCore

/// A throwaway home folder. Tests never look at or change the real one.
final class FakeHome: Sendable {
    let url: URL
    var path: String { url.path }

    init() throws {
        let base = URL(fileURLWithPath: String(cString: realpath(NSTemporaryDirectory(), nil)))
        url = base.appendingPathComponent("fettle-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
    }

    deinit {
        chmod(full("support"), 0o755)
        chmod(full(".Trash"), 0o755)
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func file(_ relative: String, bytes: Int = 8192) throws -> String {
        let file = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: file)
        return file.path
    }

    func full(_ relative: String) -> String { path + "/" + relative }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: full(relative)) }
    var trashed: [String] { (try? FileManager.default.contentsOfDirectory(atPath: full(".Trash")).sorted()) ?? [] }
    var historyFile: URL { url.appendingPathComponent("support/history.json") }

    /// Starting a second one while the first is still in use behaves like opening Fettle twice.
    func cleaner(trash: String = ".Trash", afterTrashing: @escaping @Sendable (String) throws -> Void = { _ in }) -> Cleaner {
        Cleaner(home: url, trashCan: FakeTrash(folder: full(".Trash"), returned: full(trash), afterTrashing: afterTrashing),
                historyFile: historyFile)
    }

    /// Changes the saved history, as if it had been written by a crash or another version.
    func editHistory(_ change: (inout [String: Any]) -> Void) throws {
        var saved = try JSONSerialization.jsonObject(with: Data(contentsOf: historyFile)) as! [[String: Any]]
        var items = saved[0]["items"] as! [[String: Any]]
        change(&items[0])
        saved[0]["items"] = items
        try JSONSerialization.data(withJSONObject: saved).write(to: historyFile)
    }
}

extension FakeHome {
    /// Runs real git in a folder of this home, without anyone's own git settings.
    func text(_ relative: String, _ text: String) throws {
        try file(relative)
        try Data(text.utf8).write(to: URL(fileURLWithPath: full(relative)))
    }

    func git(_ folder: String, _ commands: String...) throws {
        for command in commands {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "cd \"$1\" && git \(command)", "sh", full(folder)]
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                                   "GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@a", "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": "a@a"]
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw GitFailed(message: "git \(command): \(text)") }
        }
    }
    struct GitFailed: Error { let message: String }

    /// Makes everything in a folder look as if nobody had touched it for this long.
    func age(_ relative: String, days: Double = 100) throws {
        let date = Date().addingTimeInterval(-days * 86_400)
        let root = full(relative)
        let inside = FileManager.default.enumerator(atPath: root)?.compactMap { ($0 as? String).map { root + "/" + $0 } } ?? []
        for path in inside + [root] {
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            guard info.st_mode & S_IFMT != S_IFLNK else {
                let time = timeval(tv_sec: Int(date.timeIntervalSince1970), tv_usec: 0)
                lutimes(path, [time, time])
                continue
            }
            chmod(path, info.st_mode | 0o200) // Git makes its own files read-only.
            try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: path)
        }
    }
}

struct FakeTrash: TrashCan {
    let folder: String
    /// The same folder, possibly spelled another way.
    let returned: String
    let afterTrashing: @Sendable (String) throws -> Void

    func trash(_ path: String) throws -> String {
        var target = folder + "/" + (path as NSString).lastPathComponent
        if FileManager.default.fileExists(atPath: target) { target += " " + UUID().uuidString.prefix(6) }
        try FileManager.default.moveItem(atPath: path, toPath: target)
        try afterTrashing(path)
        return returned + "/" + (target as NSString).lastPathComponent
    }
}

/// Like a folder that macOS gives a Trash of its own.
struct ElsewhereTrash: TrashCan {
    let folder: String
    let other: String
    func trash(_ path: String) throws -> String {
        var target = other + "/" + (path as NSString).lastPathComponent
        if FileManager.default.fileExists(atPath: target) { target += " 2" }
        try FileManager.default.moveItem(atPath: path, toPath: target)
        return target
    }
}

func rule(_ id: String, _ paths: [String], _ change: (inout Rule) -> Void = { _ in }) -> Rule {
    var rule = Rule(id: id, name: id, paths: paths, consequence: .rebuilds, what: "w", ifRemoved: "r")
    change(&rule)
    return rule
}

func finding(_ paths: String..., id: String = "test") -> Finding {
    Finding(id: id, name: id, consequence: .rebuilds, what: "w", ifRemoved: "r",
            parts: paths.map { .init(path: $0, bytes: 8192) })
}

/// Says what the problem was when there is one.
func expectNoProblems(_ report: Report, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(report.problems.isEmpty, "\(report.problems.map { $0.name + ": " + $0.reason })", sourceLocation: sourceLocation)
}
