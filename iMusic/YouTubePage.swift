import SwiftUI
import Combine

/// YouTube search with yt-dlp, kept outside the page so results and a running
/// download survive switching pages.
final class YouTubeSearchModel: ObservableObject {
    static let shared = YouTubeSearchModel()

    @Published var query = ""
    @Published private(set) var searchedFor = ""
    @Published private(set) var candidates: [YouTubeCandidate] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    /// Short message under the search field, such as "Downloading…".
    @Published private(set) var status = ""
    @Published private(set) var previewingID: String?
    /// The preview that was last started, to mark its row.
    @Published private(set) var playingID: String?
    /// Only one download runs at a time.
    @Published private(set) var downloadingID: String?

    private init() {}

    func search(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        query = text
        searchedFor = text
        isLoading = true
        error = nil
        candidates = []
        Task {
            do {
                let found = try await YouTubeService.searchCandidates(query: text)
                guard searchedFor == text else { return } // a newer search started
                candidates = found
            } catch {
                guard searchedFor == text else { return }
                self.error = error.localizedDescription
            }
            isLoading = false
        }
    }

    func preview(_ candidate: YouTubeCandidate) {
        guard previewingID == nil else { return }
        previewingID = candidate.id
        status = ""
        Task {
            defer { previewingID = nil }
            do {
                let file = try await YouTubeService.previewFile(for: candidate.id)
                // The raw YouTube title and exact length, so lyrics can be matched within 2 seconds.
                let track = Track(id: "youtube-" + candidate.id, title: candidate.title, artist: candidate.channel,
                                  album: "YouTube", image: "https://i.ytimg.com/vi/\(candidate.id)/hqdefault.jpg",
                                  audio: candidate.id, duration: candidate.duration, source: .youtube)
                PlayerManager.shared.play(urlString: file.absoluteString, title: candidate.songAndArtist.song,
                                          isPreview: true, track: track)
                playingID = candidate.id
                // Start finding lyrics now, so they're ready when the lyrics panel opens.
                Task { await LyricsStore.shared.load(track) }
            } catch {
                status = "Preview failed: \(error.localizedDescription)"
            }
        }
    }

    func download(_ candidate: YouTubeCandidate) {
        guard downloadingID == nil else { return }
        downloadingID = candidate.id
        let names = candidate.songAndArtist
        status = "Downloading “\(names.song)”…"
        Task {
            defer { downloadingID = nil }
            let manager = DownloadManager.shared
            let bitrate = AppSettings.shared.quality.rawValue
            // Downloads yt-dlp the first time; a failure shows up in the result below.
            _ = try? await ToolInstaller.shared.ytDLP()
            let result: Result<URL, Error>
            do {
                result = .success(try await YouTubeService.retryingAfterUpdate {
                    try await Task.detached {
                        try manager.downloadYouTube(videoID: candidate.id, title: "\(names.artist) - \(names.song)", bitrate: bitrate)
                    }.value
                })
            } catch {
                result = .failure(error)
            }
            switch result {
            case .success(let file):
                let saved = manager.addYouTubeDownload(candidate, file: file)
                // Find the real song (title, artist, album, cover) and its lyrics, so they show offline.
                status = "Finding song details and lyrics…"
                let result = await manager.identifyYouTubeDownload(saved, youtubeTitle: candidate.title)
                let found = result.identified ? " as “\(result.track.displayName)” by \(result.track.displayArtist)" : ""
                status = "Saved\(found)\(result.hasLyrics ? " with lyrics" : ", no lyrics found"). Find it in Downloads."
            case .failure(let error):
                status = "Download failed: \(error.localizedDescription)"
            }
        }
    }

    func isDownloaded(_ candidate: YouTubeCandidate) -> Bool {
        DownloadManager.shared.hasYouTubeDownload(videoID: candidate.id)
    }
}

/// "YouTube" in the sidebar: the top 5 results for a search, each with a
/// preview and a download for only the one picked.
struct YouTubeSearchPage: View {
    @ObservedObject private var model = YouTubeSearchModel.shared
    @ObservedObject private var connection = Connectivity.shared
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("YouTube").font(.system(size: 32, weight: .bold))
                    Text("Pick the correct version before downloading (official audio, not cover/live/remix).")
                        .foregroundStyle(.secondary)
                }

                searchField

                if !model.status.isEmpty {
                    Text(model.status).font(.caption).foregroundStyle(.secondary)
                        .transition(.opacity)
                }

                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
        }
        .animation(.easeOut(duration: 0.2), value: model.status)
        .animation(.easeOut(duration: 0.2), value: model.candidates)
        // A search that failed while offline runs again once the connection is back.
        .onChange(of: connection.reconnects) {
            if model.error != nil, !model.searchedFor.isEmpty { model.search(model.searchedFor) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search YouTube", text: $model.query)
                .textFieldStyle(.plain)
                .focused($isFieldFocused)
                .onSubmit { model.search(model.query) }
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12)
        .frame(height: 34)
        .frame(maxWidth: 520)
        .background(.primary.opacity(0.07), in: Capsule())
    }

    @ViewBuilder private var content: some View {
        if model.isLoading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        } else if let error = model.error {
            LoadError(message: error) { model.search(model.searchedFor) }
        } else if model.searchedFor.isEmpty {
            ContentUnavailableView("Search YouTube", systemImage: "play.rectangle",
                                   description: Text("Find songs that aren't on Zade or Deezer, preview them, then download the right one."))
                .frame(maxWidth: .infinity, minHeight: 260)
        } else if model.candidates.isEmpty {
            ContentUnavailableView.search(text: model.searchedFor)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(model.candidates.enumerated()), id: \.element.id) { index, candidate in
                    YouTubeCandidateRow(candidate: candidate, striped: index.isMultiple(of: 2))
                }
            }
        }
    }
}

private struct YouTubeCandidateRow: View {
    let candidate: YouTubeCandidate
    let striped: Bool
    @ObservedObject private var model = YouTubeSearchModel.shared
    @ObservedObject private var player = PlayerManager.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var hovering = false

    private var isPlaying: Bool { player.isPreview && model.playingID == candidate.id }
    private var isLoadingPreview: Bool { model.previewingID == candidate.id }

    var body: some View {
        HStack(spacing: 14) {
            Button { isPlaying ? player.togglePlayPause() : model.preview(candidate) } label: {
                thumbnail
            }
            .buttonStyle(.plain)
            .disabled(model.previewingID != nil && !isLoadingPreview)
            .help("Preview")
            .accessibilityLabel(isPlaying && player.isPlaying ? "Pause preview" : "Preview \(candidate.title)")

            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.title)
                    .foregroundStyle(isPlaying ? Color.musicAccent : .primary)
                    .lineLimit(2)
                Text(candidate.channel).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(formatTime(Double(candidate.duration)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)

            downloadButton.frame(width: 26)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.primary.opacity(hovering ? 0.09 : striped ? 0.04 : 0))
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.preview(candidate) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Preview") { model.preview(candidate) }
            Button("Download This") { model.download(candidate) }
                .disabled(model.downloadingID != nil || model.isDownloaded(candidate))
            Divider()
            if let url = URL(string: candidate.webpageURL) {
                Link("Open on YouTube", destination: url)
            }
        }
    }

    private var thumbnail: some View {
        AsyncImage(url: candidate.thumbnailURL) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(.quaternary)
        }
        .frame(width: 80, height: 45)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            if hovering || isPlaying || isLoadingPreview {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.45))
                    if isLoadingPreview {
                        ProgressView().controlSize(.small).tint(.white)
                    } else if isPlaying && !hovering {
                        PlayingIndicator(isPlaying: player.isPlaying)
                    } else {
                        Image(systemName: isPlaying && player.isPlaying ? "pause.fill" : "play.fill")
                    }
                }
                .foregroundStyle(.white)
            }
        }
    }

    @ViewBuilder private var downloadButton: some View {
        if model.downloadingID == candidate.id {
            ProgressView().controlSize(.small)
                .accessibilityLabel("Downloading")
        } else if model.isDownloaded(candidate) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.musicAccent)
                .help("Downloaded")
                .accessibilityLabel("Downloaded")
        } else {
            Button { model.download(candidate) } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(model.downloadingID != nil)
            .help("Download this version")
            .accessibilityLabel("Download \(candidate.title)")
        }
    }
}
