import SwiftUI
import AppKit
import Combine

/// Shows a small floating player whenever the main window is hidden,
/// minimized or closed while a song is loaded.
final class MiniPlayerController: ObservableObject {
    static let shared = MiniPlayerController()
    static let size = NSSize(width: 340, height: 140)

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

    // MARK: Dragging, before macOS 15

    /// Where the panel and the pointer were when a drag began.
    private var dragStart: (panel: NSPoint, pointer: NSPoint)?

    func dragMoved() {
        guard let panel else { return }
        let pointer = NSEvent.mouseLocation
        let start = dragStart ?? (panel.frame.origin, pointer)
        dragStart = start
        panel.setFrameOrigin(NSPoint(x: start.panel.x + pointer.x - start.pointer.x,
                                     y: start.panel.y + pointer.y - start.pointer.y))
    }

    func dragEnded() { dragStart = nil }

    // MARK: Panel

    private func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel() -> NSPanel {
        let size = Self.size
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
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Artwork(urlString: player.currentTrack?.image, cornerRadius: 8)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.nowPlaying.isEmpty ? "Not Playing" : player.nowPlaying)
                        .font(.system(size: 13, weight: .semibold))
                    if let track = player.currentTrack {
                        Text(track.displayArtist).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(track.displayAlbum).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                TransportControls(player: player)
                VStack(spacing: 4) {
                    icon("xmark", "Close Mini Player") { MiniPlayerController.shared.close() }
                    icon("arrow.up.left.and.arrow.down.right", "Open iMusic") {
                        MiniPlayerController.shared.returnToMainWindow()
                    }
                }
            }
            ProgressScrubber(progress: player.progress)
            CurrentLyric(track: player.currentTrack, progress: player.progress)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dragsMiniPlayer()
        .glassBackground(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .tint(.musicAccent)
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
