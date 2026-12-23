import Foundation
import Testing
@testable import FettleCore

/// These run on every contributed rule, so a mistake is caught before anyone installs it.
@Suite struct RuleTests {
    let rules = try! RuleCatalog.load()

    @Test func idsAreUniqueAndSimple() {
        #expect(Set(rules.map(\.id)).count == rules.count)
        #expect(rules.allSatisfy { !$0.id.isEmpty && !$0.id.contains("/") })
    }

    @Test func everyPlaceIsAllowed() throws {
        let pathGuard = PathGuard(home: try FakeHome().url)
        for rule in rules {
            #expect(!rule.paths.isEmpty)
            for path in rule.paths {
                #expect(path.hasPrefix("~/"), "\(rule.id)")
                let example = pathGuard.home + path.dropFirst().replacingOccurrences(of: "*", with: "example")
                #expect(throws: Never.self, "\(rule.id): \(path)") { try pathGuard.checkPlace(example) }
            }
        }
    }

    @Test func everyRuleExplainsItself() {
        for rule in rules {
            for text in [rule.what, rule.ifRemoved] {
                #expect(text.count > 40 && text.hasSuffix("."), "\(rule.id)")
            }
            #expect(rule.name.contains("{app}") == (rule.perMatch == true), "\(rule.id)")
        }
    }

    /// Folders found in review that hold things nobody can rebuild.
    @Test(arguments: ["deno/location_data", "rclone/vfs", "org.R-project.R/R/renv", "ms-playwright-mcp/profile", "Homebrew/Backup/bin",
                      "ms-playwright/mcp-chrome-profile", "pypoetry/virtualenvs/a", "Siri TTS/a", "SiriTTS/a", "Proton Pass/a"])
    func neverOffersDataThatCannotBeRebuilt(_ folder: String) async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/\(folder)/file")
        let offered = FettleCore.Scanner(home: home.url, rules: rules).candidates().flatMap(\.paths)
        #expect(offered.isEmpty)
    }

    @Test func logsAreNotPreselected() {
        #expect(rules.first { $0.id == "app-logs" }?.consequence == .review)
    }

    @Test func unknownCachesAreNeverPreselected() {
        #expect(rules.last?.id == "other-caches")
        #expect(rules.last?.consequence == .review)
    }
}
