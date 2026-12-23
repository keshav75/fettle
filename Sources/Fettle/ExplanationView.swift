import FettleCore
import SwiftUI

struct ExplanationView: View {
    @Environment(Board.self) private var board

    var body: some View {
        ScrollView {
            if let finding = board.focusedFinding {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(finding.name).font(.note(23, .semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(finding.bytes.size).font(.title3).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if let changed = finding.changed {
                        let day = changed.formatted(date: .long, time: .omitted)
                        Text(finding.place == .app ? "Last opened \(day)." : "Nothing in this project has changed since \(day).")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if !finding.blockedBy.isEmpty {
                        Text("\(finding.blockedBy.formatted()) \(finding.blockedBy.count == 1 ? "is" : "are") using this. Quit first, then you can remove it.")
                            .foregroundStyle(Glaze.iron)
                    }
                    if finding.needsFinder {
                        Text("macOS needs an administrator to remove this app. Drag it to the Trash in Finder, then come back here to clear what it leaves behind.")
                            .foregroundStyle(Glaze.iron).fixedSize(horizontal: false, vertical: true)
                    }
                    Passage(title: "What it is", text: finding.what)
                    Passage(title: "If you remove it", text: finding.ifRemoved)
                    if !finding.data.isEmpty { DataChoice(finding: finding) }
                    if finding.sharedBytes > 5_000_000 {
                        Passage(title: "Shared files", text: "Another \(finding.sharedBytes.size) here is shared with copies elsewhere on your Mac. Removing it wouldn't free that part, so it isn't counted.")
                    }
                    Places(finding: finding)
                    if !finding.left.isEmpty { Leftovers(left: finding.left) }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .id(finding.id)
            } else {
                Text(board.isScanning ? "Pick anything in the list to read what it is." : "Nothing to explain right now.")
                    .font(.note(15)).foregroundStyle(.secondary).padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Glaze.slip)
    }
}

private struct Passage: View {
    let title: String
    let text: String

    /// Shows commands, written between backticks, in a typewriter face.
    private static func styled(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            Text(Self.styled(text)).font(.note(15)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Asks about the things someone made or saved in an app. Off until they turn it on.
private struct DataChoice: View {
    @Environment(Board.self) private var board
    let finding: Finding

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Passage(title: "Your data in this app", text: "\(finding.dataBytes.size) of things the app saved for you, such as documents, messages, sign-ins or downloads. This may be the only copy, so it stays unless you tick the box.")
            Toggle("Move my data to the Trash too", isOn: .init(
                get: { board.withData.contains(finding.id) },
                set: { if $0 { board.withData.insert(finding.id) } else { board.withData.remove(finding.id) } }))
                .disabled(!finding.canBeMoved)
            ForEach(finding.data, id: \.path) { part in
                Text((part.path as NSString).abbreviatingWithTildeInPath).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
        }
    }
}

private struct Leftovers: View {
    let left: [Finding.Left]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What stays").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(left, id: \.self) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text((item.path as NSString).abbreviatingWithTildeInPath).font(.callout).lineLimit(2).truncationMode(.middle)
                    Text(item.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct Places: View {
    let finding: Finding

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Where it is").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(finding.parts.prefix(5), id: \.path) { part in
                VStack(alignment: .leading, spacing: 2) {
                    Text((part.path as NSString).abbreviatingWithTildeInPath)
                        .font(.callout).lineLimit(2).truncationMode(.middle)
                    if let note = part.note {
                        Text("\(part.bytes.size). \(note)").font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.bottom, part.note == nil ? 0 : 4)
            }
            if finding.parts.count > 5 {
                Text("and \(finding.parts.count - 5) more").font(.callout).foregroundStyle(.secondary)
            }
            if finding.unreadable > 0 {
                Text("macOS kept \(finding.unreadable) folders private, so the real size may be larger.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(finding.parts.map { URL(fileURLWithPath: $0.path) })
            }
            .padding(.top, 4)
        }
    }
}

extension Finding {
    /// Where a project is, for telling apart projects with the same name.
    var projectFolder: String? {
        guard place == .project else { return nil }
        return ((String(id.dropFirst("project/".count)) as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }
}
