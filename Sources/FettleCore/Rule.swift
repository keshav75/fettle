import Foundation

/// What happens after an item is removed. This is how Fettle groups everything it finds.
public enum Consequence: String, Codable, Sendable, CaseIterable, Comparable {
    case rebuilds, redownloads, review

    public static func < (a: Self, b: Self) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// One entry in `rules.json`: where something lives and what a person should know about it.
public struct Rule: Codable, Sendable, Identifiable {
    public let id: String
    /// Shown in the list. `{app}` becomes the app's name in rules that use `perMatch`.
    public let name: String
    /// Locations starting with `~/`. `*` matches within a single folder name.
    public let paths: [String]
    public let consequence: Consequence
    public let what: String
    public let ifRemoved: String
    /// Bundle identifiers that must not be running. `*` is allowed.
    public var apps: [String]?
    /// Process names that must not be running.
    public var processes: [String]?
    /// Makes one item per folder matched by the first `*`, instead of one for the whole rule.
    public var perMatch: Bool?
    /// Folder names (matched by the first `*`) to leave out.
    public var exclude: [String]?
    /// Only match when this folder exists next to the matched one.
    public var requiresSibling: String?

    /// One item made of folders that have nothing to do with each other, such as every app's logs.
    var isLooseGroup: Bool { perMatch != true && paths.contains { $0.contains("*") } }
}

public enum RuleCatalog {
    /// The rules are built into the app, so there's no loose file to lose or tamper with.
    public static func load() throws -> [Rule] {
        try JSONDecoder().decode([Rule].self, from: Data(PackageResources.rules_json))
    }
}
