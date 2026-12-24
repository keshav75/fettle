import FettleCore
import SwiftUI

/// One page of results: a summary, the list, and a note about the selected item.
struct BoardView: View {

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Summary()
                Strip()
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 20)

            HStack(spacing: 0) {
                FindingList()
                ExplanationView().frame(width: 350)
            }
            ActionBar()
        }
    }
}

private struct Summary: View {
    @Environment(AppModel.self) private var model
    @Environment(Board.self) private var board

    private var headline: String {
        let found = board.totalBytes.size
        switch board.place {
        case .cache:
            if board.isScanning { return board.totalBytes > 0 ? "Found \(found) so far" : "Looking through your caches" }
            return board.findings.isEmpty ? "Your Mac is in fine fettle" : "Found \(found)"
        case .project:
            if board.isScanning { return board.totalBytes > 0 ? "Found \(found) so far" : "Looking for old projects" }
            return board.findings.isEmpty ? "No old projects to clear" : "Found \(found)"
        case .app:
            if board.isScanning { return "Looking through your apps" }
            return board.findings.isEmpty ? "No apps to remove" : "\(board.findings.count) apps use \(found)"
        }
    }

    private var detail: String {
        if board.isScanning {
            if board.total == 0 { return "Nothing is changed while scanning." }
            let things = switch board.place { case .cache: "places"; case .project: "projects"; case .app: "apps" }
            return "Measured \(board.measured) of \(board.total) \(things). Nothing is changed while scanning."
        }
        let disk = "Your disk has \(model.freeBytes.size) free of \(model.diskBytes.size)."
        if board.findings.isEmpty { return disk }
        switch board.place {
        case .cache:
            let easy = board.findings.filter { $0.consequence == .rebuilds }.reduce(0) { $0 + $1.bytes }
            return easy > 0 ? "\(easy.size) of it rebuilds itself. \(disk)" : disk
        case .project: return "Your tools can make these files again. The rest of each project stays as it is."
        case .app: return "What an app saved for you in your Library stays unless you say otherwise."
        }
    }

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.note(30, .medium)).contentTransition(.numericText())
                Text(detail).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if board.place == .project { Button("Search Another Folder…") { model.addFolder() } }
            Button("Scan Again") { model.scan(board) }
        }
        .disabled(model.isWorking)
    }
}

/// Everything found, as slices of one bar. Filled slices are selected.
private struct Strip: View {
    @Environment(Board.self) private var board
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let gap = 2.0
            let total = Double(max(board.totalBytes, 1))
            let room = max(space.size.width - gap * Double(max(board.findings.count - 1, 0)), 1)
            let smallest = min(3.0, room / Double(max(board.findings.count, 1)))
            let spare = room - smallest * Double(board.findings.count)
            HStack(spacing: gap) {
                ForEach(board.findings) { finding in
                    Rectangle()
                        .fill(finding.consequence.color.opacity(board.selected.contains(finding.id) ? 1 : 0.3))
                        .frame(width: smallest + spare * Double(finding.bytes) / total)
                        .overlay(alignment: .bottom) {
                            if board.focused == finding.id { Rectangle().fill(.primary).frame(height: 4) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { board.focused = finding.id }
                        .help("\(finding.name), \(finding.bytes.size)")
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: board.findings)
        }
        .frame(height: 46)
        .background(Glaze.slip)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true) // The list below says the same thing in words.
    }
}

private struct FindingList: View {
    @Environment(Board.self) private var board

    var body: some View {
        @Bindable var board = board
        List(selection: $board.focused) {
            ForEach(board.groups) { group in
                Section {
                    ForEach(group.findings) { FindingRow(finding: $0).tag($0.id) }
                } header: {
                    GroupHeader(group: group)
                }
            }
            if !board.isScanning {
                Footnote().font(.callout).foregroundStyle(.secondary).padding(.vertical, 6).selectionDisabled()
            }
        }
        .listStyle(.inset)
        .onKeyPress(.space) {
            guard let finding = board.focusedFinding else { return .ignored }
            board.toggle(finding)
            return .handled
        }
    }
}

/// What isn't in the list, and why.
private struct Footnote: View {
    @Environment(AppModel.self) private var model
    @Environment(Board.self) private var board

    var body: some View {
        switch board.place {
        case .cache:
            Text(board.findings.isEmpty ? "Nothing over 5 MB to clear. Scan again any time." : "Items under 5 MB aren't listed.")
        case .app:
            Text("Apps that came with your Mac, and apps under 5 MB, aren't listed.")
        case .project:
            VStack(alignment: .leading, spacing: 8) {
                if board.recent > 0 {
                    Text("^[\(board.recent) project](inflect: true) with changes in the last \(ProjectScanner.restDays) days left out.")
                }
                if model.addedFolders.isEmpty {
                    Text("Desktop, Documents and Downloads aren't searched unless you add them.")
                }
                ForEach(model.addedFolders, id: \.self) { folder in
                    HStack {
                        Text("Also searching \((folder as NSString).abbreviatingWithTildeInPath)").lineLimit(1).truncationMode(.middle)
                        Button("Stop") { model.removeFolder(folder) }.controlSize(.small).disabled(model.isWorking)
                    }
                }
            }
        }
    }
}

private struct GroupHeader: View {
    @Environment(Board.self) private var board
    let group: Board.Group

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Toggle("Select all in \(group.title)", isOn: .init(
                get: { board.isAllSelected(group) }, set: { board.setAll(group, $0) }))
                .labelsHidden()
                .disabled(board.isScanning || board.isLocked)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.title).font(.headline).foregroundStyle(group.color)
                Text(group.hint).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(group.bytes.size).font(.headline).monospacedDigit().foregroundStyle(.primary)
        }
        .padding(.vertical, 6)
    }
}

private struct FindingRow: View {
    @Environment(Board.self) private var board
    let finding: Finding

    var body: some View {
        HStack(spacing: 9) {
            Toggle(finding.name, isOn: .init(
                get: { board.selected.contains(finding.id) }, set: { _ in board.toggle(finding) }))
                .labelsHidden()
                .disabled(!finding.canBeMoved || board.isLocked)
            VStack(alignment: .leading, spacing: 1) {
                Text(finding.name).lineLimit(1).truncationMode(.middle)
                if let folder = finding.projectFolder {
                    // Many projects share a name, so say which one this is.
                    Text(folder).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 12)
            if !finding.blockedBy.isEmpty {
                Text("In use").font(.callout).foregroundStyle(.secondary)
                    .help("Quit \(finding.blockedBy.formatted()) first")
            } else if finding.needsFinder {
                Text("Use Finder").font(.callout).foregroundStyle(.secondary)
                    .help("An administrator has to remove this app")
            }
            Text(finding.bytes.size).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct ActionBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Board.self) private var board
    @State private var confirmsDelete = false

    var body: some View {
        HStack(spacing: 12) {
            if let done = model.latestCleanup(board) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(done.bytesInTrash.size) moved to the Trash").font(.headline)
                    Text("Your disk gets the space back once it's deleted from there.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Put Back") { Task { await model.putBack(done.id) } }
                Button("Delete for Good…") { confirmsDelete = true }
                    .confirmationDialog("Delete \(done.bytesInTrash.size) for good?", isPresented: $confirmsDelete) {
                        Button("Delete for Good", role: .destructive) { Task { await model.deleteForGood(done.id) } }
                    } message: {
                        Text("Only the items Fettle just moved are deleted. Anything else in your Trash stays. You can't undo this.")
                    }
            } else {
                Text(board.selected.isEmpty ? "Nothing selected" : "\(board.selected.count) selected, \(board.selectedBytes.size)")
                    .foregroundStyle(board.selected.isEmpty ? .secondary : .primary)
                    .monospacedDigit()
                Spacer()
            }
            if board.isLocked { Text("Checking each item once more, then moving it…").foregroundStyle(.secondary) }
            if model.isWorking { ProgressView().controlSize(.small) }
            if model.latestCleanup(board) == nil || !board.selected.isEmpty {
                Button("Move to Trash") { Task { await model.moveToTrash(board) } }
                    .buttonStyle(MainButton())
                    .keyboardShortcut(.defaultAction)
                    .disabled(board.selected.isEmpty || board.isScanning)
            }
        }
        .controlSize(.large)
        .disabled(model.isWorking)
        .padding(.horizontal, 24)
        .frame(height: 64)
        .background(alignment: .top) { Divider() }
    }
}

private struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .foregroundStyle(isEnabled ? .white : .secondary)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .background(isEnabled ? AnyShapeStyle(Glaze.action) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 7))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
