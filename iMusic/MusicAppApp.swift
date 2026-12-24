import SwiftUI

@main
struct MusicAppApp: App {
    init() {
        NowPlayingCenter.shared.start()
        PlayHistory.shared.start()
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Mini Player") { MiniPlayerController.shared.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .option])
            }
        }

        MenuBarExtra {
            MenuBarMenu()
        } label: {
            Image(nsImage: .menuBarNote)
        }
    }
}
