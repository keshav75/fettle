import SwiftUI

@main
struct FettleApp: App {
    #if DEBUG
    @State private var model = AppModel(isDemo: Demo.isOn)
    #else
    @State private var model = AppModel()
    #endif

    var body: some Scene {
        Window("Fettle", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
                .task {
                    #if DEBUG
                    if let folder = SelfTest.folder {
                        await SelfTest.run(in: folder)
                        NSApp.terminate(nil)
                        return
                    }
                    if await Demo.run(model) { return }
                    #endif
                    await model.start()
                }
        }
        .defaultSize(width: 1000, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Scan Again") { if let board = model.board { model.scan(board) } }
                    .keyboardShortcut("r")
                    .disabled(model.isWorking || model.board == nil)
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if let board = model.board { BoardView().environment(board).id(model.page) } else { HistoryView() }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $model.page) {
                    Text("Clean").tag(AppModel.Page.clean)
                    Text("Projects").tag(AppModel.Page.projects)
                    Text("Apps").tag(AppModel.Page.apps)
                    Text("History").tag(AppModel.Page.history)
                }
                .pickerStyle(.segmented)
            }
        }
        .alert(model.problems.isEmpty ? "Put back" : "Fettle couldn't do everything", isPresented: .init(
            get: { !model.problems.isEmpty || !model.notes.isEmpty },
            set: { if !$0 { model.problems = []; model.notes = [] } })) {
            Button("OK") {}
        } message: {
            Text(alertText)
        }
    }

    private var alertText: String {
        let lines = model.problems.map { "\($0.name): \($0.reason)" } + model.notes
        let more = lines.count > 6 ? ["and \(lines.count - 6) more"] : []
        return (lines.prefix(6) + more).joined(separator: "\n\n")
    }
}
