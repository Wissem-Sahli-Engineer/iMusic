import SwiftUI
import Combine

/// Whether the lyrics are open in the main window.
final class LyricsScreen: ObservableObject {
    static let shared = LyricsScreen()
    @Published var isOpen = false

    /// Plays the song, unless it is already the current one, and opens its lyrics.
    func open(_ track: Track, in tracks: [Track]) {
        let player = PlayerManager.shared
        if player.currentTrack?.id != track.id { player.play(track, in: tracks) }
        isOpen = true
    }
}

/// Cover on the left and lyrics on the right, over a blurred copy of the cover.
struct LyricsPage: View {
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        HStack(spacing: 44) {
            VStack(alignment: .leading, spacing: 14) {
                Artwork(urlString: player.currentTrack?.image, cornerRadius: 14)
                    .frame(maxWidth: 300)
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.nowPlaying).font(.system(size: 20, weight: .bold))
                        if let track = player.currentTrack {
                            PageLink.artist(track).font(.system(size: 15)).foregroundStyle(.secondary)
                            PageLink.album(track).font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(2)
                    Spacer(minLength: 8)
                    if let track = player.currentTrack {
                        LikeButton(track: track)
                        if track.source != .file, DownloadManager.canDownload(track) { DownloadButton(track: track) }
                    }
                }
                .frame(maxWidth: 300)
            }
            .frame(width: 260)

            FullLyrics(track: player.currentTrack, progress: player.progress)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop }
        .overlay(alignment: .topTrailing) {
            Button { LyricsScreen.shared.isOpen = false } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.15), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close Lyrics")
            .accessibilityLabel("Close Lyrics")
            .padding(16)
        }
        .environment(\.colorScheme, .dark)
    }

    private var backdrop: some View {
        ZStack {
            Color(white: 0.12)
            AsyncImage(url: player.currentTrack?.image.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: { Color.clear }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .blur(radius: 70, opaque: true)
            .opacity(0.7)
            Color.black.opacity(0.45)
        }
        .clipped()
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Every line of the song. Timed lyrics follow the music; click a line to jump to it.
struct FullLyrics: View {
    let track: Track?
    @ObservedObject var progress: PlaybackProgress
    @ObservedObject private var store = LyricsStore.shared

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: track?.id) {
                if let track { await store.load(track) }
            }
    }

    @ViewBuilder private var content: some View {
        if let track {
            switch store.states[track.id] {
            case .synced(let lines): timed(lines).id(track.id)
            case .plain(let text):
                ScrollView {
                    Text(text)
                        .font(.system(size: 20, weight: .semibold))
                        .lineSpacing(9)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 50)
                }
                .scrollIndicators(.never)
                .id(track.id)
            case .instrumental: message("This song is instrumental", "pianokeys")
            case .notFound:
                message(track.source == .youtube ? "No lyrics found for this YouTube version" : "No lyrics found for this song",
                        "quote.bubble")
            case .failed:
                VStack(spacing: 12) {
                    message("Couldn’t load the lyrics", "wifi.exclamationmark")
                    Button("Try Again") { Task { await store.load(track) } }
                }
            case .loading, nil: ProgressView()
            }
        } else {
            message("Play a song to see its lyrics", "quote.bubble")
        }
    }

    private func timed(_ lines: [LyricsStore.Line]) -> some View {
        let current = lines.last { $0.time <= progress.currentTime + 0.3 }?.id
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(lines) { line in
                        Button { PlayerManager.shared.seek(to: line.time) } label: {
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(Color.white.opacity(line.id == current ? 1 : 0.35))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    }
                }
                .padding(.vertical, 220)
            }
            .scrollIndicators(.never)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                       .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .onChange(of: current, initial: true) {
                withAnimation(.easeInOut(duration: 0.4)) {
                    proxy.scrollTo(current ?? lines.first?.id, anchor: .center)
                }
            }
        }
    }

    private func message(_ text: String, _ icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 34))
            Text(text).font(.system(size: 16, weight: .medium))
        }
        .foregroundStyle(.secondary)
    }
}
