import SwiftUI
import AppKit
import Combine

/// Shows a small floating player whenever the main window is hidden,
/// minimized or closed while a song is loaded.
final class MiniPlayerController: ObservableObject {
    static let shared = MiniPlayerController()
    static let width: CGFloat = 320

    /// Set by the main window; reopens it after it was closed.
    var openMainWindow: (() -> Void)?

    /// Opened from the menu or the player bar, so it stays beside the main window.
    private var isPinned = false
    /// Closed by hand; stays closed until the main window has been back.
    private var isDismissed = false
    private var panel: NSPanel?
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    func start() {
        guard cancellables.isEmpty else { return }
        let names: [Notification.Name] = [
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification,
        ]
        for name in names {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &cancellables)
        }
        PlayerManager.shared.$nowPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }

    private var mainWindows: [NSWindow] {
        NSApp.windows.filter { !($0 is NSPanel) && $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    private var isMainVisible: Bool {
        !NSApp.isHidden && mainWindows.contains { $0.isVisible && !$0.isMiniaturized }
    }

    private func refresh() {
        let mainVisible = isMainVisible
        if mainVisible { isDismissed = false }
        let hasSong = !PlayerManager.shared.nowPlaying.isEmpty
        if isPinned || (!mainVisible && hasSong && !isDismissed) { show() } else { panel?.orderOut(nil) }
    }

    func toggle() {
        if panel?.isVisible == true { close() } else { isPinned = true; refresh() }
    }

    func close() {
        isPinned = false
        isDismissed = true
        panel?.orderOut(nil)
    }

    func returnToMainWindow() {
        isPinned = false
        NSApp.unhide(nil)
        NSApp.activate()
        // Hidden windows come back a moment after unhide.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
            if !isMainVisible {
                if let window = mainWindows.first(where: \.isMiniaturized) {
                    window.deminiaturize(nil)
                } else {
                    openMainWindow?()
                }
            }
            refresh()
        }
    }

    // MARK: Panel

    static func height(showsLyrics: Bool) -> CGFloat { showsLyrics ? 372 : 152 }

    func resize(showsLyrics: Bool) {
        guard let panel else { return }
        var frame = panel.frame
        let height = Self.height(showsLyrics: showsLyrics)
        frame.origin.y += frame.height - height   // keep the top edge still
        frame.size.height = height
        panel.setFrame(frame, display: true, animate: true)
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel() -> NSPanel {
        let lyrics = UserDefaults.standard.object(forKey: MiniPlayerView.lyricsKey) as? Bool ?? true
        let size = NSSize(width: Self.width, height: Self.height(showsLyrics: lyrics))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.canHide = false              // stays when the app is hidden
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.title = "Mini Player"
        let host = ClickThroughHostingView(rootView: MiniPlayerView())
        host.sizingOptions = []
        panel.contentView = host
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 20, y: screen.maxY - size.height - 20))
        }
        return panel
    }
}

/// Lets the first click press a button even while another app is in front.
private final class ClickThroughHostingView: NSHostingView<MiniPlayerView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct MiniPlayerView: View {
    static let lyricsKey = "miniPlayerShowsLyrics"

    @ObservedObject private var player = PlayerManager.shared
    @AppStorage(MiniPlayerView.lyricsKey) private var showsLyrics = true

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Artwork(urlString: player.currentTrack?.image, cornerRadius: 8)
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.nowPlaying.isEmpty ? "Not Playing" : player.nowPlaying)
                        .font(.system(size: 14, weight: .semibold))
                    if let track = player.currentTrack {
                        Text(track.displayArtist).font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(track.displayAlbum).font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 4) {
                    icon("xmark", "Close Mini Player") { MiniPlayerController.shared.close() }
                    icon("arrow.up.left.and.arrow.down.right", "Open iMusic") {
                        MiniPlayerController.shared.returnToMainWindow()
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())

            ProgressScrubber(progress: player.progress)

            HStack {
                if let track = player.currentTrack {
                    LikeButton(track: track)
                } else {
                    Color.clear.frame(width: 24, height: 24)
                }
                Spacer()
                TransportControls(player: player)
                Spacer()
                icon("quote.bubble\(showsLyrics ? ".fill" : "")", showsLyrics ? "Hide Lyrics" : "Show Lyrics") {
                    showsLyrics.toggle()
                    MiniPlayerController.shared.resize(showsLyrics: showsLyrics)
                }
            }

            if showsLyrics {
                Divider()
                LyricsView(track: player.currentTrack, progress: player.progress)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.primary.opacity(0.12))
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .tint(.musicAccent)
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
