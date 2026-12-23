import Foundation

/// A small, predictable wildcard matcher: `*` matches within one folder name and never crosses `/`.
enum Glob {
    struct Match: Equatable {
        let path: String
        /// The folder name matched by the first `*`, if the pattern has one.
        let wildcard: String?
    }

    static func matches(_ name: String, _ pattern: String) -> Bool {
        fnmatch(pattern, name, FNM_PERIOD | FNM_CASEFOLD) == 0
    }

    /// Expands a `~/…` pattern to the paths that exist.
    static func expand(_ pattern: String, home: String) -> [Match] {
        guard pattern.hasPrefix("~/") else { return [] }
        var matches = [Match(path: home, wildcard: nil)]
        for part in pattern.dropFirst(2).split(separator: "/").map(String.init) {
            matches = matches.flatMap { base -> [Match] in
                if part.contains("*") {
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
                    return names.sorted().filter { self.matches($0, part) }
                        .map { Match(path: base.path + "/" + $0, wildcard: base.wildcard ?? $0) }
                }
                let path = base.path + "/" + part
                var info = stat()
                return lstat(path, &info) == 0 ? [Match(path: path, wildcard: base.wildcard)] : []
            }
        }
        return matches
    }
}
