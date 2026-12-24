import SwiftUI
import WebKit

/// Searches YouTube with the official YouTube Data API v3.
enum YouTubeService {
    /// API key from https://console.cloud.google.com (enable "YouTube Data API v3").
    /// While this is empty, YouTube search is skipped.
    static let apiKey = ""

    static var isConfigured: Bool { !apiKey.isEmpty }

    static func search(query: String) async throws -> [Track] {
        guard isConfigured else { return [] }
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/search")
        components?.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "videoCategoryId", value: "10"), // Music
            URLQueryItem(name: "videoEmbeddable", value: "true"),
            URLQueryItem(name: "maxResults", value: "15"),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "key", value: apiKey),
        ]
        guard let url = components?.url else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(SearchResponse.self, from: data).items.compactMap(\.track)
    }

    private struct SearchResponse: Decodable {
        let items: [Item]

        struct Item: Decodable {
            let id: ID
            let snippet: Snippet

            struct ID: Decodable { let videoId: String? }
            struct Snippet: Decodable {
                let title: String
                let channelTitle: String
                let thumbnails: [String: Thumbnail]
            }
            struct Thumbnail: Decodable { let url: String }

            var track: Track? {
                guard let videoID = id.videoId else { return nil }
                let image = snippet.thumbnails["high"] ?? snippet.thumbnails["medium"] ?? snippet.thumbnails["default"]
                return Track(id: "youtube-" + videoID, title: snippet.title, artist: snippet.channelTitle,
                             album: "YouTube", image: image?.url, audio: videoID, duration: nil, source: .youtube)
            }
        }
    }
}

/// Plays YouTube videos in YouTube's own embedded player, as their terms require.
/// The play state is read from the page so the now-playing bar stays in sync.
final class YouTubePlayer {
    let webView: WKWebView
    private var pollTask: Task<Void, Never>?
    private var endedReported = false

    /// Called with (currentTime, duration, isPlaying) about twice a second.
    var onUpdate: ((Double, Double, Bool) -> Void)?
    /// Called once when the video reaches the end.
    var onEnded: (() -> Void)?

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: configuration)
    }

    func load(videoID: String) {
        guard let url = URL(string: "https://www.youtube.com/embed/\(videoID)?autoplay=1&playsinline=1&rel=0") else { return }
        var request = URLRequest(url: url)
        // The embedded player refuses to play without a referrer.
        request.setValue("https://imusic.app", forHTTPHeaderField: "Referer")
        endedReported = false
        webView.load(request)
        startPolling()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    func play() { run("v.play()") }
    func pause() { run("v.pause()") }
    func seek(to seconds: Double) { run("v.currentTime = \(seconds)") }
    func setVolume(_ volume: Double) { run("v.volume = \(volume)") }

    private func run(_ statement: String) {
        webView.evaluateJavaScript("(() => { const v = document.querySelector('video'); if (v) { \(statement) } })()")
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.poll()
            }
        }
    }

    private func poll() {
        let script = """
        (() => { const v = document.querySelector('video');
          return v ? [v.currentTime, v.duration || 0, !v.paused, v.ended] : null })()
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self, let values = result as? [Any], values.count == 4 else { return }
            let time = (values[0] as? Double) ?? 0
            let duration = (values[1] as? Double) ?? 0
            let playing = (values[2] as? Bool) ?? false
            let ended = (values[3] as? Bool) ?? false
            self.onUpdate?(time, duration, playing)
            if ended, !self.endedReported {
                self.endedReported = true
                self.onEnded?()
            }
        }
    }
}

/// Shows the embedded YouTube player.
struct YouTubePlayerView: NSViewRepresentable {
    let player: YouTubePlayer

    func makeNSView(context: Context) -> WKWebView { player.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
