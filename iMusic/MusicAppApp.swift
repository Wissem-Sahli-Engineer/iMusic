import SwiftUI

@main
struct MusicAppApp: App {
    init() {
        // Must run before anything reads saved songs, likes or playlists.
        SandboxMigration.restoreIfNeeded()
        AppSettings.shared.applyAppearance()
        NowPlayingCenter.shared.start()
        PlayHistory.shared.start()
        Shortcuts.start()
        Updater.shared.start()
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            AccentRoot { ContentView() }
        }
        .defaultSize(AppSettings.shared.windowSize.size ?? CGSize(width: 1440, height: 900))
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Playlist…") { PlaylistStore.shared.startNew() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .appInfo) { UpdateMenuItem() }
            // Settings open inside the main window rather than in a window of their own.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { NotificationCenter.default.post(name: .showSettings, object: nil) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Controls") { PlaybackMenu() }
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

/// iMusic used to run in the App Sandbox, which kept its settings in
/// ~/Library/Containers/<app>/. Without the sandbox it reads ~/Library/Preferences,
/// so on the first launch this copies over liked songs, playlists, downloads and the like.
enum SandboxMigration {
    private static let doneKey = "restoredSandboxData"

    static func restoreIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey), let id = Bundle.main.bundleIdentifier else { return }
        let old = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Containers/\(id)/Data/Library/Preferences/\(id).plist")
        guard let saved = NSDictionary(contentsOf: old) as? [String: Any] else { return }
        // Copy only what is missing, so nothing saved since is overwritten.
        // Window sizes and other system keys start with "NS" and are left alone.
        for (key, value) in saved where !key.hasPrefix("NS") && defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: doneKey)
    }
}

/// Applies the app colour from Settings. Changing it redraws the window, so every
/// view picks up the new colour at once.
struct AccentRoot<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        content()
            .tint(settings.accent.color)
            .id(settings.accent)
    }
}

extension Notification.Name {
    /// Asks the main window to show Settings.
    static let showSettings = Notification.Name("iMusicShowSettings")
}
