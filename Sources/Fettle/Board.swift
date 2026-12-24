import FettleCore
import SwiftUI

/// The results on one page: what was found, what's selected and how the scan is going.
@MainActor @Observable
final class Board {
    struct Group: Identifiable {
        let id: String
        let title: String
        let hint: String
        let color: Color
        let findings: [Finding]
        var bytes: Int64 { findings.reduce(0) { $0 + $1.bytes } }
    }

    let place: Place
    var findings: [Finding] = []
    var selected: Set<Finding.ID> = []
    var focused: Finding.ID?

    var hasScanned = false
    var isScanning = false
    var measured = 0
    var total = 0
    /// Apps whose own data goes too, because someone ticked the box.
    private(set) var withData: Set<Finding.ID> = []
    /// Nothing can be ticked or unticked while the chosen items are on their way, because it would come too late.
    var isLocked = false
    /// Projects left out because they changed recently.
    var recent = 0

    /// The cleanup that was just made from here, shown at the bottom until the next scan.
    var latest: Cleanup.ID?
    /// The list as it was before that cleanup, so putting things back doesn't need a new scan.
    var before: [Finding] = []
    /// Apps came or went after that cleanup, so the old list isn't right any more.
    private(set) var isOutdated = false
    var scanTask: Task<Void, Never>?

    init(_ place: Place) { self.place = place }

    var totalBytes: Int64 { findings.reduce(0) { $0 + $1.bytes } }
    var chosen: [Finding] { findings.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { chosen.reduce(0) { $0 + $1.bytes + (withData.contains($1.id) ? $1.dataBytes : 0) } }
    var focusedFinding: Finding? { findings.first { $0.id == focused } }

    /// Caches are grouped by what happens next, projects and apps by how long they've been left alone.
    var groups: [Group] {
        let all: [Group]
        switch place {
        case .cache:
            all = Consequence.allCases.map { consequence in
                Group(id: consequence.rawValue, title: consequence.title, hint: consequence.hint, color: consequence.color,
                      findings: findings.filter { $0.consequence == consequence })
            }
        case .project, .app:
            let ages = Dictionary(grouping: findings) { Age($0.changed) }
            all = Age.allCases.map { age in
                let words = place == .app ? age.appWords : age.projectWords
                return Group(id: "\(age)", title: words.title, hint: words.hint, color: .primary, findings: ages[age] ?? [])
            }
        }
        return all.filter { !$0.findings.isEmpty }
    }

    enum Age: CaseIterable {
        case years, halfYear, months, recent, unknown

        init(_ changed: Date?) {
            guard let changed else { self = .unknown; return }
            let days = -changed.timeIntervalSinceNow / 86_400
            self = days > 365 ? .years : days > 182 ? .halfYear : days > 30 ? .months : .recent
        }

        var projectWords: (title: String, hint: String) {
            switch self {
            case .years: ("Untouched for over a year", "You may be done with these.")
            case .halfYear: ("Untouched for over 6 months", "You can get the files back if you return to one.")
            case .months: ("Untouched for over a month", "You might still be working on some of these.")
            case .recent, .unknown: ("Changed recently", "You're probably still working on these.")
            }
        }

        var appWords: (title: String, hint: String) {
            switch self {
            case .years: ("Not opened for over a year", "You may not need these any more.")
            case .halfYear: ("Not opened for over 6 months", "You can install one again if you miss it.")
            case .months: ("Not opened for over a month", "You might still use some of these.")
            case .recent: ("Opened in the last month", "You're probably still using these.")
            case .unknown: ("No record of being opened", "macOS doesn't know, so check before you remove one.")
            }
        }
    }

    func reset() {
        scanTask?.cancel()
        findings = []
        selected = []
        withData = []
        focused = nil
        latest = nil
        before = []
        isOutdated = false
        measured = 0
        total = 0
        recent = 0
        hasScanned = true
        isScanning = true
    }

    func add(_ finding: Finding) {
        findings.append(finding)
        sort()
        // Only caches that rebuild themselves are chosen for people. Projects are always theirs to pick.
        if place == .cache, finding.consequence == .rebuilds, finding.blockedBy.isEmpty { selected.insert(finding.id) }
    }

    private func sort() {
        switch place {
        case .cache: findings.sort { ($0.consequence, $1.bytes, $0.id) < ($1.consequence, $0.bytes, $1.id) }
        case .project, .app:
            let order = Age.allCases
            func rank(_ finding: Finding) -> Int { order.firstIndex(of: Age(finding.changed))! }
            findings.sort { (rank($0), $1.bytes, $0.id) < (rank($1), $0.bytes, $1.id) }
        }
    }

    /// Takes out what was moved. Every choice is cleared too, so a box ticked last time can't count next time.
    func took(_ moved: Set<String>) {
        before = findings
        isOutdated = false
        selected = []
        withData = []
        show(before, without: moved)
    }

    /// Shows the list from before the cleanup again, apart from what's still in the Trash.
    func gotBack(allExcept away: Set<String>) { show(before, without: away) }

    private func show(_ list: [Finding], without gone: Set<String>) {
        let paths = Set(list.flatMap { ($0.parts + $0.data).map(\.path) }).subtracting(gone)
        withAnimation(.snappy) { findings = list.compactMap { $0.keeping(paths) } }
        selected.formIntersection(findings.map(\.id))
        if focusedFinding == nil { focused = findings.first?.id }
    }

    func replace(with list: [Finding]) {
        isOutdated = true
        findings = list
        sort()
        selected.formIntersection(list.filter(\.canBeMoved).map(\.id))
        withData.formIntersection(list.map(\.id))
        if focusedFinding == nil { focused = findings.first?.id }
    }

    // MARK: Select

    func toggle(_ finding: Finding) {
        guard finding.canBeMoved, !isLocked else { return }
        if selected.remove(finding.id) == nil { selected.insert(finding.id) }
    }

    func isAllSelected(_ group: Group) -> Bool {
        let available = group.findings.filter(\.canBeMoved)
        return !available.isEmpty && available.allSatisfy { selected.contains($0.id) }
    }

    func setData(_ finding: Finding, _ on: Bool) {
        guard !isLocked else { return }
        if on { withData.insert(finding.id) } else { withData.remove(finding.id) }
    }

    func setAll(_ group: Group, _ on: Bool) {
        guard !isLocked else { return }
        let ids = group.findings.filter(\.canBeMoved).map(\.id)
        if on { selected.formUnion(ids) } else { selected.subtract(ids) }
    }
}
