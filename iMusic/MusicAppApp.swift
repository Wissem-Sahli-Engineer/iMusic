import SwiftUI

@main
struct MusicAppApp: App {
    init() {
        // Must run before anything reads saved songs, likes or playlists.
        BundleIDMigration.moveIfNeeded()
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

/// iMusic's bundle ID was a temporary one from Xcode before it became com.wissemsahli.imusic.
/// macOS keeps settings per bundle ID, so this copies likes, playlists, history and settings
/// from the old ID once. Files (downloads, stats, covers) are in folders named "iMusic", not
/// after the ID, so they stay where they are. Nothing is overwritten or deleted.
enum BundleIDMigration {
    static let oldID = "devplaceholder.SWG1WSSS.iMusic"
    private static let doneKey = "movedFromOldBundleID"

    static func moveIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey), Bundle.main.bundleIdentifier != oldID else { return }
        // Through the preferences system, which has the latest values even if the file lags behind.
        let old = defaults.persistentDomain(forName: oldID)
            ?? NSDictionary(contentsOf: URL.libraryDirectory.appending(path: "Preferences/\(oldID).plist")) as? [String: Any]
            ?? [:]
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: doneKey)
    }
}

/// iMusic used to run in the App Sandbox, which kept everything in
/// ~/Library/Containers/<app>/Data/Library. Without the sandbox it uses ~/Library, so this
/// copies over songs, playlists, covers and settings. It only adds what is missing:
/// nothing is overwritten, moved or deleted, in the old place or the new one.
enum SandboxMigration {
    private static let settingsKey = "restoredSandboxData"
    private static let filesKey = "restoredSandboxFiles"

    static func restoreIfNeeded() {
        let defaults = UserDefaults.standard
        guard let id = Bundle.main.bundleIdentifier else { return }
        let old = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Containers/\(id)/Data/Library", directoryHint: .isDirectory)

        // Files first: a downloaded song whose file is missing is dropped from the list.
        // If something could not be copied, the next launch tries again.
        if !defaults.bool(forKey: filesKey), FileManager.default.fileExists(atPath: old.path),
           copyFiles(from: old.appending(path: "Application Support"), to: .applicationSupportDirectory) {
            defaults.set(true, forKey: filesKey)
        }

        guard !defaults.bool(forKey: settingsKey),
              let saved = NSDictionary(contentsOf: old.appending(path: "Preferences/\(id).plist")) as? [String: Any]
        else { return }
        // Window sizes and other system keys start with "NS" and are left alone.
        for (key, value) in saved where !key.hasPrefix("NS") && defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: settingsKey)
    }

    /// Copies downloads, playlist covers, listening stats and imported music.
    /// Returns false if anything could not be copied.
    nonisolated static func copyFiles(from old: URL, to new: URL) -> Bool {
        let music = "My Music/library.json"
        // Before the copy, which adds the old list itself if there is none yet.
        let hadMusic = FileManager.default.fileExists(atPath: new.appending(path: music).path)
        var done = true
        for folder in ["iMusic", "My Music"] where !copyMissing(old.appending(path: folder), new.appending(path: folder)) {
            done = false
        }
        if hadMusic, !addSongs(from: old.appending(path: music), to: new.appending(path: music)) { done = false }
        return done
    }

    private nonisolated static func copyMissing(_ old: URL, _ new: URL) -> Bool {
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: old.path, isDirectory: &isFolder) else { return true }
        do {
            guard files.fileExists(atPath: new.path) else {
                try files.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.copyItem(at: old, to: new)
                return true
            }
            guard isFolder.boolValue else { return true }
            var done = true
            for name in try files.contentsOfDirectory(atPath: old.path)
            where !copyMissing(old.appending(path: name), new.appending(path: name)) {
                done = false
            }
            return done
        } catch {
            return false
        }
    }

    /// Adds the songs in the old My Music list that the new list doesn't have.
    private nonisolated static func addSongs(from old: URL, to new: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: old.path) else { return true }
        func songs(_ file: URL) -> [[String: Any]]? {
            (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]
        }
        func id(_ song: [String: Any]) -> String? { (song["track"] as? [String: Any])?["id"] as? String }
        // A list that can't be read is left exactly as it is.
        guard let before = songs(old), let now = songs(new) else { return false }
        let known = Set(now.compactMap(id))
        let missing = before.filter { song in id(song).map { !known.contains($0) } ?? false }
        guard !missing.isEmpty else { return true }
        guard let data = try? JSONSerialization.data(withJSONObject: now + missing) else { return false }
        return (try? data.write(to: new, options: .atomic)) != nil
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
