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
            }
            CommandMenu("Mode") {
                Button("Grid") { state.mode = .grid }.keyboardShortcut("1")
                Button("Compare") { state.mode = .compare }.keyboardShortcut("2")
            }
        }
    }
}
