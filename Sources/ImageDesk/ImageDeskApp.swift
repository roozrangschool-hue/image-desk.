import SwiftUI

@main
struct ImageDeskApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1000, minHeight: 650)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { state.chooseFolder() }
                    .keyboardShortcut("o")
                Button("New Folder") { state.newFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Enclosing Folder") { state.goUp() }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                Divider()
                Button("Rename…") { state.renameSelected() }
                    .keyboardShortcut("r")
                Button("Move to Trash") { state.trashSelected() }
                    .keyboardShortcut(.delete, modifiers: .command)
            }
            CommandMenu("Mode") {
                Button("Grid") { state.mode = .grid }.keyboardShortcut("1")
                Button("Compare") { state.mode = .compare }.keyboardShortcut("2")
            }
        }
    }
}
