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

// MARK: - YouTube fallback with yt-dlp

/// One YouTube search result offered as a fallback.
nonisolated struct YouTubeCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let channel: String
    /// Length in seconds.
    let duration: Int
    var thumbnailURL: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg") }
    var webpageURL: String { "https://www.youtube.com/watch?v=\(id)" }

    /// "Imagine Dragons - Believer (Official Music Video)" → artist "Imagine Dragons", song "Believer".
    /// Without a " - ", the channel is used as the artist.
    var songAndArtist: (song: String, artist: String) {
        // Drops brackets that describe the video rather than the song.
        let noise = ["official", "video", "lyric", "audio", "visualizer", "hd", "4k", "mv", "clip"]
        var cleaned = title
        for match in title.matches(of: /\s*[\(\[][^\)\]]*[\)\]]/) {
            let inside = match.output.lowercased()
            if noise.contains(where: inside.contains) { cleaned = cleaned.replacingOccurrences(of: String(match.output), with: "") }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if let range = cleaned.range(of: " - ") {
            let artist = cleaned[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let song = cleaned[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty && !song.isEmpty { return (song, artist) }
        }
        return (cleaned, channel.replacingOccurrences(of: " - Topic", with: ""))
    }
}

nonisolated enum YTDLPError: LocalizedError {
    case notInstalled
    case failed(String)
    /// Only this video can't be used (private, removed, age-restricted…). YouTube itself works,
    /// so this never counts as YouTube being down, and updating yt-dlp wouldn't help.
    case videoProblem(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: "YouTube isn’t set up yet. Check your internet connection and try again."
        case .failed(let message): "yt-dlp failed: \(message)"
        case .videoProblem(let reason): reason
        }
    }

    /// Turns yt-dlp's error about one video into a plain reason, or returns the error as it was.
    static func classify(_ error: Error) -> Error {
        guard case YTDLPError.failed(let message) = error else { return error }
        let lower = message.lowercased()
        // "Sign in to confirm you're not a bot" is YouTube blocking yt-dlp: a real outage, kept as is.
        if lower.contains("not a bot") { return error }
        let reasons: [(words: [String], reason: String)] = [
            (["private video", "video is private"], "This video is private."),
            (["confirm your age", "age-restricted", "inappropriate for some users"], "YouTube only shows this video to signed-in adults."),
            (["not available in your country", "blocked it in your country", "geo restrict", "not made this video available in your country"],
             "This video isn’t available in your country."),
            (["members-only", "join this channel", "members only"], "This video is only for the channel’s members."),
            (["premieres in", "live event will begin", "is live", "live stream"], "This is a live stream or premiere, so it can’t be saved yet."),
            (["copyright", "removed by the uploader", "account associated with this video has been terminated", "video has been removed"],
             "This video was removed from YouTube."),
            (["requested format is not available"], "This video has no audio iMusic can play."),
            (["video unavailable", "this video is not available", "does not exist"], "This video isn’t available."),
        ]
        for entry in reasons where entry.words.contains(where: lower.contains) {
            return YTDLPError.videoProblem(entry.reason)
        }
        return error
    }
}

extension YouTubeService {
    /// Top 5 YouTube results. Only reads metadata; nothing is downloaded.
    nonisolated static func searchCandidates(query: String) async throws -> [YouTubeCandidate] {
        let output = try await runYTDLP(["ytsearch5:\(query)", "--dump-json", "--flat-playlist", "--no-warnings"],
                                        provesItWorks: false) // searching often still works when songs don't
        // One JSON object per line.
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let entry = try? JSONDecoder().decode(Entry.self, from: Data(line.utf8)) else { return nil }
            return YouTubeCandidate(id: entry.id, title: entry.title ?? "Untitled",
                                    channel: entry.channel ?? entry.uploader ?? "",
                                    duration: Int(entry.duration ?? 0))
        }
    }

    /// Asks YouTube for the audio of its very first video, without downloading it, to see whether songs work.
    nonisolated static func checkVideo() async throws {
        _ = try await runYTDLP(["-f", "bestaudio[ext=m4a]/bestaudio[ext=mp4]", "--simulate", "--no-playlist", "--no-warnings",
                                "https://www.youtube.com/watch?v=jNQXAC9IVRw"])
    }

    /// A direct audio stream link, for previewing without downloading.
    /// Prefers the M4A stream, because AVPlayer can't play YouTube's WebM/Opus audio.
    nonisolated static func streamURL(for videoID: String) async throws -> URL {
        let output = try await runYTDLP(["-f", "bestaudio[ext=m4a]/bestaudio", "-g", "--no-warnings",
                                         "https://www.youtube.com/watch?v=\(videoID)"])
        let line = output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line, let url = URL(string: line) else { throw YTDLPError.failed("no stream link returned") }
        return url
    }

    /// Audio for previewing, fetched by yt-dlp into the cache (no conversion).
    /// YouTube refuses stream links outside yt-dlp, so the audio can't be streamed directly.
    /// A second preview of the same video is instant.
    nonisolated static func previewFile(for videoID: String) async throws -> URL {
        let folder = URL.cachesDirectory.appending(path: "YouTube Previews", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        if let cached = existing.first(where: { $0.deletingPathExtension().lastPathComponent == videoID
                                                && $0.pathExtension != "part" }) {
            return cached
        }
        _ = try await runYTDLP(["-f", "bestaudio[ext=m4a]/bestaudio", "--no-playlist", "--no-warnings", "-q",
                                "-o", folder.path + "/%(id)s.%(ext)s",
                                "https://www.youtube.com/watch?v=\(videoID)"])
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard let file = files.first(where: { $0.deletingPathExtension().lastPathComponent == videoID }) else {
            throw YTDLPError.failed("the preview wasn't saved")
        }
        return file
    }

    private nonisolated struct Entry: Decodable {
        let id: String
        let title: String?
        let channel: String?
        let uploader: String?
        let duration: Double?
    }

    // MARK: Running yt-dlp

    /// iMusic's own copy (see Tools), or Homebrew's if that's all there is.
    /// Callers make sure it's installed first with `ToolInstaller.shared.ytDLP()`.
    nonisolated static func ytDLPPath() throws -> URL {
        if Tools.ytDLP.isInstalled { return Tools.ytDLP.path }
        if let homebrew = homebrewYTDLP() { return homebrew }
        throw YTDLPError.notInstalled
    }

    /// Homebrew's yt-dlp on Apple Silicon, then on Intel, then whatever the login shell finds.
    nonisolated static func homebrewYTDLP() -> URL? {
        for path in ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        // Apps don't get the Terminal's PATH, so ask a login shell.
        if let found = try? runSync(URL(fileURLWithPath: "/bin/zsh"), ["-lc", "which yt-dlp"])
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !found.isEmpty, FileManager.default.isExecutableFile(atPath: found) {
            return URL(fileURLWithPath: found)
        }
        return nil
    }

    /// A Deno the person installed themselves, which yt-dlp finds on its own.
    nonisolated static func systemDeno() -> URL? {
        ["/opt/homebrew/bin/deno", "/usr/local/bin/deno"]
            .first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    /// Arguments added to every yt-dlp run: iMusic's Deno, which YouTube needs, when it's there.
    /// (A Deno from Homebrew is found by yt-dlp on its own.)
    nonisolated static func withRuntime(_ arguments: [String]) -> [String] {
        Tools.deno.isInstalled ? ["--js-runtimes", "deno:\(Tools.deno.path.path)"] + arguments : arguments
    }

    /// Runs yt-dlp off the main thread and returns what it printed.
    /// The first time, it downloads yt-dlp.
    nonisolated static func runYTDLP(_ arguments: [String], provesItWorks: Bool = true) async throws -> String {
        try await retryingAfterUpdate {
            try await ServiceStatus.track(.youtube, provesItWorks: provesItWorks) {
                let executable = try await ToolInstaller.shared.ytDLP()
                let arguments = withRuntime(arguments)
                do {
                    return try await Task.detached { try runSync(executable, arguments) }.value
                } catch {
                    throw YTDLPError.classify(error)
                }
            }
        }
    }

    /// Does something with yt-dlp. If yt-dlp fails and a newer one is out, installs it and tries once more.
    nonisolated static func retryingAfterUpdate<T>(_ work: () async throws -> T) async throws -> T {
        let started = Date()
        do {
            return try await work()
        } catch YTDLPError.failed(let message) {
            guard await ToolInstaller.shared.fixYouTube(started: started) == .updated else { throw YTDLPError.failed(message) }
            return try await work()
        }
    }

    /// Runs a program and waits for it. Call from a background thread.
    /// `onLine` gets each line it prints as it goes, for progress.
    nonisolated static func runSync(_ executable: URL, _ arguments: [String],
                                    onLine: (@Sendable (String) -> Void)? = nil) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // A Homebrew yt-dlp needs Python (and finds Deno) from Homebrew, which isn't on an app's PATH.
        var environment = ProcessInfo.processInfo.environment
        // Xcode injects debugging libraries through DYLD_* variables; they break Python.
        for key in environment.keys where key.hasPrefix("DYLD_") || key.hasPrefix("__XPC_DYLD_") {
            environment[key] = nil
        }
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        process.environment = environment

        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        // Both pipes are read at the same time, so neither fills up and blocks the program.
        let printed = OutputReader(output.fileHandleForReading, onLine: onLine)
        let complaints = OutputReader(errors.fileHandleForReading, onLine: onLine)
        process.waitUntilExit()
        let data = printed.finish(), errorData = complaints.finish()

        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last { $0.contains("ERROR") }.map(String.init)
                ?? String(decoding: errorData, as: UTF8.self).split(whereSeparator: \.isNewline).last.map(String.init)
                ?? "exit code \(process.terminationStatus)"
            throw YTDLPError.failed(message)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// yt-dlp's progress, from lines like "[download]  42.3% of 4.72MiB at 1.1MiB/s".
    nonisolated static func downloadPercent(in line: String) -> Double? {
        guard line.contains("[download]"),
              let match = line.firstMatch(of: /(\d{1,3}(?:\.\d+)?)%/), let value = Double(match.1) else { return nil }
        return min(value / 100, 1)
    }
}

/// Reads a pipe on its own thread until the program closes it, passing on whole lines.
nonisolated private final class OutputReader: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var pending = ""
    private let thread: Thread
    private let done = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle, onLine: (@Sendable (String) -> Void)?) {
        var reader: OutputReader?
        thread = Thread {
            while let chunk = try? handle.read(upToCount: 16_384), !chunk.isEmpty {
                reader?.add(chunk, onLine: onLine)
            }
            reader?.done.signal()
        }
        reader = self
        thread.start()
    }

    private func add(_ chunk: Data, onLine: (@Sendable (String) -> Void)?) {
        lock.withLock { data.append(chunk) }
        guard let onLine else { return }
        // Progress lines end in a carriage return, other lines in a newline.
        pending += String(decoding: chunk, as: UTF8.self)
        while let end = pending.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(pending[..<end])
            pending.removeSubrange(...end)
            if !line.isEmpty { onLine(line) }
        }
    }

    /// Waits for the end of the output and returns all of it.
    func finish() -> Data {
        done.wait()
        return lock.withLock { data }
    }
}
