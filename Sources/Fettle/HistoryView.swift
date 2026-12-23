import FettleCore
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.cleanups.isEmpty {
            VStack(spacing: 8) {
                Text("Nothing removed yet").font(.note(22, .medium))
                Text("Everything you move to the Trash with Fettle is listed here, so you can put it back.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(model.cleanups) { cleanup in
                    CleanupHeader(cleanup: cleanup)
                    ForEach(cleanup.items) { ItemRow(cleanup: cleanup.id, item: $0) }
                }
            }
            .listStyle(.inset)
            .disabled(model.isWorking)
        }
    }
}

private struct CleanupHeader: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsDelete = false
    let cleanup: Cleanup

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(cleanup.date.formatted(date: .long, time: .shortened)).font(.note(17, .medium)).foregroundStyle(.primary)
            Spacer()
            if !cleanup.deletable.isEmpty {
                if !cleanup.inTrash.isEmpty {
                    Text("\(cleanup.bytesInTrash.size) in the Trash").monospacedDigit().foregroundStyle(.secondary)
                    if cleanup.canPutAllBack {
                        Button("Put All Back") { Task { await model.putBack(cleanup.id) } }
                    }
                }
                Button("Delete for Good…") { confirmsDelete = true }
                    .confirmationDialog("Delete \(cleanup.deletable.reduce(0) { $0 + $1.bytes }.size) for good?", isPresented: $confirmsDelete) {
                        Button("Delete for Good", role: .destructive) { Task { await model.deleteForGood(cleanup.id) } }
                    } message: {
                        Text("Only the items from this cleanup are deleted. Anything else in your Trash stays. You can't undo this.")
                    }
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

private struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let cleanup: Cleanup.ID
    let item: TrashedItem

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.wasReplaced == true ? "\(item.name), the copy that was replaced" : item.name)
                Text((item.originalPath as NSString).abbreviatingWithTildeInPath)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 16)
            Text(item.bytes.size).monospacedDigit().foregroundStyle(.secondary)
            Group {
                switch item.state {
                case .inTrash: Button("Put Back") { Task { await model.putBack(cleanup, item: item.id) } }
                case .deleting: Button("Finish Deleting") { Task { await model.deleteForGood(cleanup, item: item.id) } }
                case .moving: Text("Look in the Trash")
                case .putBack: Text("Put back")
                case .deleted: Text("Deleted")
                case .gone: Text("No longer in the Trash")
                }
            }
            .foregroundStyle(.secondary)
            .frame(width: 150, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }
}
