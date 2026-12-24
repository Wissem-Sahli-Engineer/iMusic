import SwiftUI
import AppKit
import Combine

/// Stops the music after a while, or when the current song ends.
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()

    enum Mode: Equatable {
        case at(Date)
        case endOfSong
    }

    @Published private(set) var mode: Mode?
    private var timer: Timer?

    func start(minutes: Int) {
        cancel()
        let date = Date(timeIntervalSinceNow: Double(minutes) * 60)
        mode = .at(date)
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                SleepTimer.shared.cancel()
                PlayerManager.shared.fadeOutAndPause()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopAtEndOfSong() {
        cancel()
        mode = .endOfSong
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        mode = nil
    }
}

struct SleepTimerMenu: View {
    @ObservedObject private var sleep = SleepTimer.shared

    var body: some View {
        switch sleep.mode {
        case .at(let date): Text("Stops at \(date.formatted(date: .omitted, time: .shortened))")
        case .endOfSong: Text("Stops after this song")
        case nil: EmptyView()
        }
        if sleep.mode != nil {
            Button("Turn Off Sleep Timer") { sleep.cancel() }
            Divider()
        }
        ForEach([15, 30, 45, 60], id: \.self) { minutes in
            Button("\(minutes) Minutes") { sleep.start(minutes: minutes) }
        }
        Button("End of Song") { sleep.stopAtEndOfSong() }
    }
}

/// Moon button in Up Next; coloured while the timer is on.
struct SleepTimerButton: View {
    @ObservedObject private var sleep = SleepTimer.shared

    var body: some View {
        let isOn = sleep.mode != nil
        Menu { SleepTimerMenu() } label: {
            Image(systemName: isOn ? "moon.zzz.fill" : "moon.zzz")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn ? Color.white : .secondary)
                .frame(width: 32, height: 24)
                .background(isOn ? Color.musicAccent : .primary.opacity(0.08), in: Capsule())
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sleep Timer")
        .accessibilityLabel(isOn ? "Sleep Timer, on" : "Sleep Timer")
    }
}

/// The Controls menu at the top of the screen, with keyboard shortcuts.
struct PlaybackMenu: View {
    @ObservedObject private var player = PlayerManager.shared
    @ObservedObject private var liked = LikedSongs.shared
    @ObservedObject private var lyrics = LyricsScreen.shared
    @AppStorage("showsQueue") private var showsQueue = false

    var body: some View {
        // Never disabled: macOS can be late to enable menu items again, which would
        // block their shortcuts. Each does nothing when no song is loaded.
        // The space bar also plays and pauses; see Shortcuts.
        Button(player.isPlaying ? "Pause" : "Play") { player.togglePlayPause() }
            .keyboardShortcut("p", modifiers: .command)
        Button("Next") { player.next() }
            .keyboardShortcut(.rightArrow, modifiers: .command)
        Button("Previous") { if !player.nowPlaying.isEmpty { player.previous() } }
            .keyboardShortcut(.leftArrow, modifiers: .command)
        Divider()
        Button("Volume Up") { player.volume = min(player.volume + 0.1, 1) }
            .keyboardShortcut(.upArrow, modifiers: .command)
        Button("Volume Down") { player.volume = max(player.volume - 0.1, 0) }
            .keyboardShortcut(.downArrow, modifiers: .command)
        Divider()
        Picker("Repeat", selection: $player.repeatMode) {
            Text("Off").tag(RepeatMode.off)
            Text("All").tag(RepeatMode.all)
            Text("One Song").tag(RepeatMode.one)
        }
        Picker("Crossfade", selection: $player.crossfade) {
            Text("Off").tag(0)
            ForEach([3, 6, 9, 12], id: \.self) { Text("\($0) Seconds").tag($0) }
        }
        Menu("Sleep Timer") { SleepTimerMenu() }
        Divider()
        if let track = player.currentTrack {
            Button(liked.contains(track) ? "Remove from Liked Songs" : "Add to Liked Songs") { liked.toggle(track) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
        }
        Button(lyrics.isOpen ? "Hide Lyrics" : "Show Lyrics") { if !player.nowPlaying.isEmpty { lyrics.isOpen.toggle() } }
            .keyboardShortcut("l", modifiers: .command)
        Button(showsQueue ? "Hide Up Next" : "Show Up Next") { showsQueue.toggle() }
            .keyboardShortcut("u", modifiers: [.command, .option])
        Button("Search") { Shortcuts.search.send() }
            .keyboardShortcut("f", modifiers: .command)
    }
}

/// Keys that need care because they also mean something while typing.
enum Shortcuts {
    /// Asks the main window to put the cursor in the search field.
    static let search = PassthroughSubject<Void, Never>()
    private static var monitor: Any?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    /// Returns true if the key was used.
    private static func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, window.attachedSheet == nil, !window.isSheet else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let arrows: ClosedRange<UInt16> = 123...126
        if let text = window.firstResponder as? NSText {
            // While typing, Command-arrow moves the cursor instead of changing the song.
            guard modifiers == .command, arrows.contains(event.keyCode) else { return false }
            text.keyDown(with: event)
            return true
        }
        let space: UInt16 = 49
        guard event.keyCode == space, modifiers.isEmpty, !event.isARepeat,
              !(NSApp.isFullKeyboardAccessEnabled && window.firstResponder !== window) else { return false }
        PlayerManager.shared.togglePlayPause()
        return true
    }
}
