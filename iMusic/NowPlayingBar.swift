import SwiftUI

/// Floating player at the bottom of the window.
struct NowPlayingBar: View {
    @ObservedObject private var player = PlayerManager.shared

    @ObservedObject private var lyrics = LyricsScreen.shared
    @AppStorage("showsQueue") private var showsQueue = false

    private var isIdle: Bool { player.nowPlaying.isEmpty }

    private func toggleLyrics() {
        if !isIdle { lyrics.isOpen.toggle() }
    }

    var body: some View {
        HStack(spacing: 18) {
            TransportControls(player: player)

            HStack(spacing: 12) {
                RadioButton(size: 13)
                Button(action: toggleLyrics) {
                    Artwork(urlString: player.currentTrack?.image, cornerRadius: 6)
                        .frame(width: 42, height: 42)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true) // the title does the same
                VStack(alignment: .leading, spacing: 1) {
                    Button(action: toggleLyrics) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(isIdle ? "Not Playing" : player.nowPlaying)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(isIdle ? .secondary : .primary)
                            if let artist = player.currentTrack?.displayArtist {
                                Text(artist).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if !isIdle { ProgressScrubber(progress: player.progress) }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 4) {
                if let track = player.currentTrack {
                    LikeButton(track: track)
                    if track.source != .file, !player.isPreview, DownloadManager.canDownload(track) {
                        DownloadButton(track: track)
                    }
                }
                Button(action: toggleLyrics) {
                    Image(systemName: lyrics.isOpen ? "quote.bubble.fill" : "quote.bubble").font(.system(size: 13))
                        .foregroundStyle(lyrics.isOpen ? Color.musicAccent : .secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isIdle)
                .help(lyrics.isOpen ? "Hide Lyrics" : "Show Lyrics")
                .accessibilityLabel(lyrics.isOpen ? "Hide Lyrics" : "Show Lyrics")
                Button { showsQueue.toggle() } label: {
                    Image(systemName: "list.bullet").font(.system(size: 13))
                        .foregroundStyle(showsQueue ? Color.musicAccent : .secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showsQueue ? "Hide Up Next" : "Show Up Next")
                .accessibilityLabel(showsQueue ? "Hide Up Next" : "Show Up Next")
                Button { MiniPlayerController.shared.toggle() } label: {
                    Image(systemName: "pip").font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Mini Player with Lyrics")
                .accessibilityLabel("Mini Player")
            }

            HStack(spacing: 6) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                Slider(value: $player.volume, in: 0...1)
                    .controlSize(.mini)
                    .frame(width: 84)
                    .accessibilityLabel("Volume")
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 64)
        .frame(maxWidth: 780)
        .background(.background.opacity(0.55), in: Capsule())
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }
}

/// Previous, play / pause and next.
struct TransportControls: View {
    @ObservedObject var player: PlayerManager

    var body: some View {
        HStack(spacing: 14) {
            control("backward.fill", "Previous", size: 14) { player.previous() }
                .disabled(player.nowPlaying.isEmpty)
            control(player.isPlaying ? "pause.fill" : "play.fill",
                    player.isPlaying ? "Pause" : "Play", size: 20) { player.togglePlayPause() }
                .disabled(player.nowPlaying.isEmpty)
            control("forward.fill", "Next", size: 14) { player.next() }
                .disabled(!player.hasNext)
        }
    }

    private func control(_ icon: String, _ label: String, size: CGFloat,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .frame(width: 26, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Thin progress line that can be dragged to seek.
struct ProgressScrubber: View {
    @ObservedObject var progress: PlaybackProgress
    @State private var dragFraction: Double?

    private var fraction: Double {
        if let dragFraction { return dragFraction }
        guard progress.duration > 0 else { return 0 }
        return min(max(progress.currentTime / progress.duration, 0), 1)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(formatTime(fraction * progress.duration))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.2))
                    Capsule().fill(Color.primary.opacity(0.85)).frame(width: geo.size.width * fraction)
                }
                .frame(height: dragFraction == nil ? 4 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { dragFraction = min(max($0.location.x / geo.size.width, 0), 1) }
                        .onEnded { _ in
                            if let dragFraction, progress.duration > 0 {
                                PlayerManager.shared.seek(to: dragFraction * progress.duration)
                            }
                            dragFraction = nil
                        }
                )
            }
            .frame(height: 12)
            Text(formatTime(progress.duration))
        }
        .font(.system(size: 10))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(formatTime(progress.currentTime)) of \(formatTime(progress.duration))")
        .accessibilityAdjustableAction { direction in
            let step: Double = direction == .increment ? 10 : -10
            PlayerManager.shared.seek(to: min(max(progress.currentTime + step, 0), progress.duration))
        }
    }
}
