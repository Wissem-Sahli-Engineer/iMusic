import SwiftUI

@main
struct MusicAppApp: App {
    init() {
        NowPlayingCenter.shared.start()
        PlayHistory.shared.start()
        Shortcuts.start()
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Playlist…") { PlaylistStore.shared.startNew() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("Controls") { PlaybackMenu() }
            CommandGroup(after: .windowArrangement) {
                Button("Mini Player") { MiniPlayerController.shared.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .option])
            }
        }

        Settings { SettingsView().tint(.musicAccent) }

        MenuBarExtra {
            MenuBarMenu()
        } label: {
            Image(nsImage: .menuBarNote)
        }
    }
}
