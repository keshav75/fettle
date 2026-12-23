import FettleCore
import SwiftUI

struct CleanView: View {
    @Environment(AppModel.self) private var model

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

    private var headline: String {
        if model.isScanning { return model.totalBytes == 0 ? "Looking through your caches" : "Found \(model.totalBytes.size) so far" }
        return model.findings.isEmpty ? "Your Mac is in fine fettle" : "Found \(model.totalBytes.size)"
    }

    private var detail: String {
        if model.isScanning { return "Measured \(model.measured) of \(model.total) places. Nothing is changed while scanning." }
        let disk = "Your disk has \(model.freeBytes.size) free of \(model.diskBytes.size)."
        let easy = model.group(.rebuilds).reduce(0) { $0 + $1.bytes }
        return easy > 0 ? "\(easy.size) of it rebuilds itself. \(disk)" : disk
    }

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.note(30, .medium)).contentTransition(.numericText())
                Text(detail).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Button("Scan Again") { model.scan() }.disabled(model.isScanning || model.isWorking)
        }
    }
}

/// Everything found, as slices of one bar. Filled slices are selected.
private struct Strip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let gap = 2.0
            let total = Double(max(model.totalBytes, 1))
            let room = max(space.size.width - gap * Double(max(model.findings.count - 1, 0)), 1)
            let smallest = min(3.0, room / Double(max(model.findings.count, 1)))
            let spare = room - smallest * Double(model.findings.count)
            HStack(spacing: gap) {
                ForEach(model.findings) { finding in
                    Rectangle()
                        .fill(finding.consequence.color.opacity(model.selected.contains(finding.id) ? 1 : 0.3))
                        .frame(width: smallest + spare * Double(finding.bytes) / total)
                        .overlay(alignment: .bottom) {
                            if model.focused == finding.id { Rectangle().fill(.primary).frame(height: 4) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.focused = finding.id }
                        .help("\(finding.name), \(finding.bytes.size)")
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: model.findings)
        }
        .frame(height: 46)
        .background(Glaze.slip)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true) // The list below says the same thing in words.
    }
}

private struct FindingList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.focused) {
            ForEach(Consequence.allCases, id: \.self) { consequence in
                let group = model.group(consequence)
                if !group.isEmpty {
                    Section {
                        ForEach(group) { FindingRow(finding: $0).tag($0.id) }
                    } header: {
                        GroupHeader(consequence: consequence, bytes: group.reduce(0) { $0 + $1.bytes })
                    }
                }
            }
            if !model.isScanning {
                Text(model.findings.isEmpty ? "Nothing over 5 MB to clear. Scan again any time." : "Items under 5 MB aren't listed.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6).selectionDisabled()
            }
        }
        .listStyle(.inset)
        .onKeyPress(.space) {
            guard let finding = model.focusedFinding else { return .ignored }
            model.toggle(finding)
            return .handled
        }
    }
}

private struct GroupHeader: View {
    @Environment(AppModel.self) private var model
    let consequence: Consequence
    let bytes: Int64

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Toggle("Select all in \(consequence.title)", isOn: .init(
                get: { model.isAllSelected(consequence) }, set: { model.setAll(consequence, $0) }))
                .labelsHidden()
                .disabled(model.isScanning)
            VStack(alignment: .leading, spacing: 1) {
                Text(consequence.title).font(.headline).foregroundStyle(consequence.color)
                Text(consequence.hint).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(bytes.size).font(.headline).monospacedDigit().foregroundStyle(.primary)
        }
        .padding(.vertical, 6)
    }
}

private struct FindingRow: View {
    @Environment(AppModel.self) private var model
    let finding: Finding

    var body: some View {
        HStack(spacing: 9) {
            Toggle(finding.name, isOn: .init(
                get: { model.selected.contains(finding.id) }, set: { _ in model.toggle(finding) }))
                .labelsHidden()
                .disabled(!finding.blockedBy.isEmpty)
            Text(finding.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            if !finding.blockedBy.isEmpty {
                Text("In use").font(.callout).foregroundStyle(.secondary)
                    .help("Quit \(finding.blockedBy.formatted()) first")
            }
            Text(finding.bytes.size).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct ActionBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsDelete = false

    var body: some View {
        HStack(spacing: 12) {
            if let done = model.latestCleanup {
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
                Text(model.selected.isEmpty ? "Nothing selected" : "\(model.selected.count) selected, \(model.selectedBytes.size)")
                    .foregroundStyle(model.selected.isEmpty ? .secondary : .primary)
                    .monospacedDigit()
                Spacer()
            }
            if model.isWorking { ProgressView().controlSize(.small) }
            if model.latestCleanup == nil || !model.selected.isEmpty {
                Button("Move to Trash") { Task { await model.moveToTrash() } }
                    .buttonStyle(MainButton())
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selected.isEmpty || model.isScanning)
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
