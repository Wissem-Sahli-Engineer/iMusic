import SwiftUI

extension Color {
    /// The app colour chosen in Settings.
    static var musicAccent: Color { AppSettings.shared.accent.color }
}

/// Rounded cover art with a neutral placeholder.
struct Artwork: View {
    let urlString: String?
    var cornerRadius: CGFloat = 8
    /// Covers that failed while offline load again when the connection is back.
    @ObservedObject private var connection = Connectivity.shared

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: urlString.flatMap(URL.init(string:))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Rectangle().fill(.quaternary)
                            .overlay { Image(systemName: "music.note").foregroundStyle(.secondary) }
                    }
                }
                .id(connection.reconnects)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08))
            }
            .contentShape(Rectangle()) // covers that aren't square don't take clicks outside
            .accessibilityHidden(true)
    }
}

/// Animated bars shown on the song that is playing.
struct PlayingIndicator: View {
    let isPlaying: Bool

    var body: some View {
        Image(systemName: "waveform")
            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
            .accessibilityLabel(isPlaying ? "Playing" : "Paused")
    }
}

/// Square cover with title and artist, used on Home.
struct TrackCard: View {
    let track: Track
    let tracks: [Track]
    @ObservedObject private var player = PlayerManager.shared
    @State private var hovering = false

    private var isCurrent: Bool { player.currentTrack?.id == track.id }

    /// One click plays (or pauses the song already playing); a double click opens its lyrics.
    private func play() {
        if isCurrent { player.togglePlayPause() } else { player.play(track, in: tracks) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
                Artwork(urlString: track.image, cornerRadius: 10)
                    .overlay(alignment: .bottomLeading) {
                        if hovering || isCurrent {
                            Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(.black.opacity(0.55), in: Circle())
                                .padding(10)
                        }
                    }
                    .shadow(color: .black.opacity(hovering ? 0.25 : 0.12), radius: hovering ? 10 : 5, y: 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.displayName)
                        .foregroundStyle(isCurrent ? Color.musicAccent : .primary)
                    Text(track.displayArtist).foregroundStyle(.secondary)
                }
                .font(.system(size: 13))
                .lineLimit(1)
            }
            .frame(width: 168)
            .contentShape(Rectangle())
        .onTapGesture(count: 2) { LyricsScreen.shared.open(track, in: tracks) }
        .onTapGesture(perform: play)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { play() }
        .accessibilityAction(named: "Show Lyrics") { LyricsScreen.shared.open(track, in: tracks) }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .contextMenu {
            TrackMenu(track: track)
        }
        .draggable(track)
        .help("\(track.displayName) – \(track.displayArtist)")
        .accessibilityLabel("\(track.displayName), \(track.displayArtist)")
    }
}

/// Song list with striped rows.
struct SongList: View {
    let tracks: [Track]
    /// Set for a playlist: its songs can be reordered and removed.
    var playlistID: Playlist.ID?

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                let row = SongRow(track: track, tracks: tracks, striped: index.isMultiple(of: 2), playlistID: playlistID)
                if let playlistID {
                    row.modifier(SongDrop { PlaylistStore.shared.place($0, before: track, in: playlistID) })
                } else {
                    row
                }
            }
            if let playlistID {
                Color.clear.frame(height: 40).contentShape(Rectangle())
                    .modifier(SongDrop { PlaylistStore.shared.place($0, before: nil, in: playlistID) })
            }
        }
    }
}

struct SongRow: View {
    let track: Track
    let tracks: [Track]
    let striped: Bool
    var playlistID: Playlist.ID?
    @ObservedObject private var player = PlayerManager.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var hovering = false

    private var isCurrent: Bool { player.currentTrack?.id == track.id }

    private func activate() {
        if isCurrent { player.togglePlayPause() } else { player.play(track, in: tracks) }
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: activate) {
                Artwork(urlString: track.image, cornerRadius: 5)
                    .frame(width: 40, height: 40)
                    .overlay {
                        if hovering || isCurrent {
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.black.opacity(0.45))
                            Group {
                                if hovering {
                                    Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                                } else {
                                    PlayingIndicator(isPlaying: player.isPlaying)
                                }
                            }
                            .foregroundStyle(.white)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCurrent && player.isPlaying ? "Pause \(track.displayName)" : "Play \(track.displayName)")

            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayName).foregroundStyle(isCurrent ? Color.musicAccent : .primary)
                PageLink.artist(track).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            PageLink.album(track)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            LikeButton(track: track)

            if track.source != .file, DownloadManager.canDownload(track) {
                DownloadButton(track: track)
            } else {
                Color.clear.frame(width: 22) // keeps columns lined up
            }

            Text(track.duration.map { formatTime(Double($0)) } ?? "")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.primary.opacity(hovering ? 0.09 : striped ? 0.04 : 0))
        }
        .contentShape(Rectangle())
        .onTapGesture { LyricsScreen.shared.open(track, in: tracks) }
        .accessibilityAction(named: "Show Lyrics") { LyricsScreen.shared.open(track, in: tracks) }
        .onHover { hovering = $0 }
        .draggable(track)
        .contextMenu {
            TrackMenu(track: track)
            if let playlistID {
                Button("Remove from Playlist") { PlaylistStore.shared.remove(track, from: playlistID) }
            }
            Divider()
            if track.source == .file {
                Button("Remove from My Music", role: .destructive) { MyMusic.shared.remove(track) }
            } else if DownloadManager.canDownload(track) {
                if case .finished = downloads.state(of: track) {
                    Button("Show in Finder") { downloads.reveal(track) }
                    if track.source == .youtube {
                        // For YouTube songs saved before details and lyrics were looked up.
                        Button("Find Song Details & Lyrics") {
                            Task { await downloads.identifyYouTubeDownload(track, youtubeTitle: "\(track.artist) - \(track.title)") }
                        }
                    }
                    Button("Remove Download", role: .destructive) { downloads.remove(track) }
                } else {
                    Button("Download") { downloads.download(track) }
                        .disabled(downloads.state(of: track) == .downloading)
                }
            }
        }
    }
}

/// Download button for a song row: an arrow, a spinner while saving,
/// then a checkmark that shows the file in Finder.
struct DownloadButton: View {
    let track: Track
    @ObservedObject private var downloads = DownloadManager.shared

    var body: some View {
        Group {
            switch downloads.state(of: track) {
            case .downloading:
                ProgressView().controlSize(.mini)
                    .accessibilityLabel("Downloading \(track.displayName)")
            case .finished:
                Button { downloads.reveal(track) } label: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.musicAccent)
                }
                .help("Downloaded – Show in Finder")
                .accessibilityLabel("Show \(track.displayName) in Finder")
            case .failed(let message):
                Button { downloads.download(track) } label: {
                    Image(systemName: "exclamationmark.arrow.circlepath").foregroundStyle(.orange)
                }
                .help("Download failed: \(message). Click to try again.")
                .accessibilityLabel("Download failed. Try again")
            case nil where downloads.isQueued(track):
                Button { downloads.cancelQueued([track]) } label: {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                }
                .help("Waiting to download. Click to skip this song.")
                .accessibilityLabel("Waiting to download \(track.displayName). Skip")
            case nil:
                Button { downloads.download(track) } label: {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                }
                .help("Download to play offline")
                .accessibilityLabel("Download \(track.displayName)")
            }
        }
        .buttonStyle(.plain)
        // Same size as the heart beside it, so the two line up everywhere.
        .font(.system(size: 13))
        .frame(width: 22, height: 24)
        .contentShape(Rectangle())
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
}
