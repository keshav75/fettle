import Foundation
import Testing
@testable import FettleCore

@Suite struct PathGuardTests {
    let home: FakeHome
    let pathGuard: PathGuard

    init() throws {
        home = try FakeHome()
        pathGuard = PathGuard(home: home.url)
    }

    private func refusal(_ path: String) -> PathGuard.Refusal? {
        do throws(PathGuard.Refusal) { try pathGuard.check(path); return nil } catch { return error }
    }

    @Test(arguments: [
        "Library/Caches/Homebrew/a", ".npm/_cacache/a", "Library/Developer/Xcode/DerivedData/a", ".gradle/caches/a",
        ".cache/uv/a", "Library/Application Support/Slack/Code Cache/a", "Library/Caches/com.apple.dt.Xcode/a",
    ])
    func allowsKnownCaches(_ file: String) throws {
        try home.file(file)
        #expect(refusal(home.full((file as NSString).deletingLastPathComponent)) == nil)
    }

    @Test(arguments: [
        "", "Documents", "Documents/taxes", "Desktop", "Library", "Library/Caches", "Library/Logs", ".cache",
        ".npm", ".gradle", ".ssh", "Library/Application Support", "Library/Application Support/Slack",
        "Library/Application Support/Slack/Local Storage", "Library/Application Support/a/b/Cache",
        "Library/CachesOther/a", "Pictures/Photos Library.photoslibrary",
    ])
    func refusesEverythingElse(_ relative: String) throws {
        let path = relative.isEmpty ? home.path : home.full(relative)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        #expect(refusal(path) == .outsideAllowedPlaces)
    }

    @Test(arguments: ["/", "/System/Library/Caches/x", "/Library/Caches/x", "/Users/Shared/x", "/etc"])
    func refusesSystemPaths(_ path: String) { #expect(refusal(path) != nil) }

    @Test func refusesTricks() throws {
        try home.file("Documents/a")
        for path in [
            home.full("Library/Caches/../../Documents"), home.full("Library/Caches/x/.."), home.full("Library/Caches/./x"),
            home.full("Library/Caches//x"), home.full("Library/Caches/x/"), "Library/Caches/x", "~/Library/Caches/x", "",
            home.full("Library/Caches/x\ny"),
        ] { #expect(refusal(path) == .malformed, "\(path)") }
    }

    @Test(arguments: [
        "com.apple.Safari", "com.1password.1password", "COM.1Password.x", "com.bitwarden.desktop", "Keychains", "CloudKit", "Proton Pass", "proton-pass",
        "NordPass", "KeyPassX", "Zoho Vault", "2FAS", "Ente Auth", "Monero", "Exodus", "Ledger Live", "docker-secrets-engine",
    ])
    func refusesProtectedNames(_ name: String) throws {
        try home.file("Library/Caches/\(name)/inner/a")
        #expect(refusal(home.full("Library/Caches/\(name)")) == .protected)
        #expect(refusal(home.full("Library/Caches/\(name)/inner")) == .protected)
    }

    @Test func refusesLinksAnywhereAlongThePath() throws {
        try home.file("Documents/inner/a")
        try home.file("Library/Caches/real/a")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: home.full("Library/Caches/leaf"), withDestinationPath: home.full("Documents"))
        try fm.createSymbolicLink(atPath: home.full(".cache"), withDestinationPath: home.full("Documents"))
        #expect(refusal(home.full("Library/Caches/leaf")) == .link)
        #expect(refusal(home.full("Library/Caches/leaf/inner")) == .link)
        #expect(refusal(home.full(".cache/inner")) == .link)
    }

    @Test func reportsMissing() { #expect(refusal(home.full("Library/Caches/nope")) == .missing) }
}
