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
    /// Projects left out because they changed recently.
    var recent = 0

    /// The cleanup that was just made from here, shown at the bottom until the next scan.
    var latest: Cleanup.ID?
    /// The list as it was before that cleanup, so putting things back doesn't need a new scan.
    var before: [Finding] = []
    var scanTask: Task<Void, Never>?

    init(_ place: Place) { self.place = place }

    var totalBytes: Int64 { findings.reduce(0) { $0 + $1.bytes } }
    var selection: [Finding] { findings.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selection.reduce(0) { $0 + $1.bytes } }
    var focusedFinding: Finding? { findings.first { $0.id == focused } }

    /// Caches are grouped by what happens next, projects by how long they've been left alone.
    var groups: [Group] {
        let all: [Group]
        switch place {
        case .cache:
            all = Consequence.allCases.map { consequence in
                Group(id: consequence.rawValue, title: consequence.title, hint: consequence.hint, color: consequence.color,
                      findings: findings.filter { $0.consequence == consequence })
            }
        case .project:
            let ages = Dictionary(grouping: findings) { Age($0.changed) }
            all = Age.allCases.map { age in
                Group(id: "\(age)", title: age.title, hint: age.hint, color: .primary, findings: ages[age] ?? [])
            }
        }
        return all.filter { !$0.findings.isEmpty }
    }

    enum Age: CaseIterable {
        case years, halfYear, months

        init(_ changed: Date?) {
            let days = -(changed ?? .now).timeIntervalSinceNow / 86_400
            self = days > 365 ? .years : days > 182 ? .halfYear : .months
        }

        var title: String {
            switch self {
            case .years: "Untouched for over a year"
            case .halfYear: "Untouched for over 6 months"
            case .months: "Untouched for over a month"
            }
        }

        var hint: String {
            switch self {
            case .years: "You may be done with these."
            case .halfYear: "You can get the files back if you return to one."
            case .months: "You might still be working on some of these."
            }
        }
    }

    func reset() {
        scanTask?.cancel()
        findings = []
        selected = []
        focused = nil
        latest = nil
        before = []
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
        case .project:
            let order = Age.allCases
            func rank(_ finding: Finding) -> Int { order.firstIndex(of: Age(finding.changed))! }
            findings.sort { (rank($0), $1.bytes, $0.id) < (rank($1), $0.bytes, $1.id) }
        }
    }

    /// Takes out what was moved, or brings back what was put back.
    func keep(_ paths: Set<String>, of list: [Finding]) {
        withAnimation(.snappy) { findings = list.compactMap { $0.keeping(paths) } }
        selected.formIntersection(findings.map(\.id))
        if focusedFinding == nil { focused = findings.first?.id }
    }

    // MARK: Select

    func toggle(_ finding: Finding) {
        guard finding.blockedBy.isEmpty else { return }
        if selected.remove(finding.id) == nil { selected.insert(finding.id) }
    }

    func isAllSelected(_ group: Group) -> Bool {
        let available = group.findings.filter(\.blockedBy.isEmpty)
        return !available.isEmpty && available.allSatisfy { selected.contains($0.id) }
    }

    func setAll(_ group: Group, _ on: Bool) {
        let ids = group.findings.filter(\.blockedBy.isEmpty).map(\.id)
        if on { selected.formUnion(ids) } else { selected.subtract(ids) }
    }
}
