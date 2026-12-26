import SwiftUI
import Combine

/// Finds lyrics on lrclib.net, a free service that needs no account.
/// Only the song title and artist are sent.
final class LyricsStore: ObservableObject {
    struct Line: Identifiable {
        let id: Int
        let time: Double
        let text: String
    }

    enum State {
        case loading, instrumental, notFound, failed
        case synced([Line])
        case plain(String)
    }

    static let shared = LyricsStore()
    @Published private(set) var states: [String: State] = [:]

    private struct Match: Decodable {
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    func load(_ track: Track) async {
        switch states[track.id] {
        case nil, .failed: break
        default: return
        }
        // Downloaded songs keep their lyrics in a file, so they show offline too.
        if let saved = DownloadManager.shared.savedLyrics(for: track) {
            states[track.id] = Self.state(fromSaved: saved)
            return
        }
        states[track.id] = .loading
        var parts = URLComponents(string: "https://lrclib.net/api/search")!
        if track.source == .youtube {
            // YouTube titles carry extras like "(Official Video)"; search with a cleaned title.
            let cleaned = Self.youtubeQuery(track)
            parts.queryItems = [URLQueryItem(name: "track_name", value: cleaned.track)]
            if !cleaned.artist.isEmpty {
                parts.queryItems?.append(URLQueryItem(name: "artist_name", value: cleaned.artist))
            }
        } else {
            parts.queryItems = [URLQueryItem(name: "track_name", value: Self.searchTitle(track)),
                                URLQueryItem(name: "artist_name", value: track.displayArtist)]
        }
        // Unstructured, so that closing the lyrics does not cancel the request.
        let url = parts.url!
        let result = await Task { try await URLSession.shared.data(from: url) }.result
        guard case .success(let (data, response)) = result,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let matches = try? JSONDecoder().decode([Match].self, from: data) else {
            states[track.id] = .failed
            let error: Error = if case .failure(let error) = result { error } else { URLError(.badServerResponse) }
            ServiceStatus.report(.lyrics, error: error)
            return
        }
        ServiceStatus.report(.lyrics, error: nil)
        states[track.id] = track.source == .youtube ? Self.bestForYouTube(matches, for: track)
                                                    : Self.best(matches, for: track)

        // Songs downloaded before lyrics were saved get them now.
        if DownloadManager.shared.localFile(for: track) != nil, let text = savableText(of: track) {
            DownloadManager.shared.saveLyrics(text, for: track)
        }
    }

    // MARK: Saving with downloads

    /// Drops a song's lyrics so the next load looks them up again, e.g. after its details changed.
    func forget(_ track: Track) { states[track.id] = nil }

    /// Fetches the lyrics if needed and returns them ready to save:
    /// timed lyrics as LRC ("[01:23.45] words"), otherwise plain text.
    func lyricsForDownload(_ track: Track) async -> String? {
        await load(track)
        // Another view may have started loading this song first; wait for it.
        for _ in 0..<100 {
            guard case .loading = states[track.id] else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return savableText(of: track)
    }

    private func savableText(of track: Track) -> String? {
        switch states[track.id] {
        case .synced(let lines):
            return lines.map { line in
                let minutes = Int(line.time) / 60
                let seconds = line.time - Double(minutes * 60)
                return String(format: "[%02d:%05.2f] %@", minutes, seconds, line.text)
            }.joined(separator: "\n")
        case .plain(let text): return text
        default: return nil
        }
    }

    /// Reads lyrics saved by `lyricsForDownload`.
    private static func state(fromSaved text: String) -> State {
        let lines = parse(text)
        return lines.isEmpty ? .plain(text) : .synced(lines)
    }

    /// Lyrics without timestamps, for the song file's own lyrics field.
    static func plainText(fromSaved text: String) -> String {
        let lines = parse(text)
        return lines.isEmpty ? text : lines.map(\.text).joined(separator: "\n")
    }

    /// Some titles repeat the artist, as in "Artist - Song".
    private static func searchTitle(_ track: Track) -> String {
        let prefix = track.displayArtist + " - "
        guard track.displayName.lowercased().hasPrefix(prefix.lowercased()) else { return track.displayName }
        return String(track.displayName.dropFirst(prefix.count))
    }

    /// Accepts only the same artist and nearly the same length, so that the
    /// lyrics of another song with this title are never shown.
    private static func best(_ matches: [Match], for track: Track) -> State {
        let same = matches.filter { match in
            guard match.artistName?.caseInsensitiveCompare(track.displayArtist) == .orderedSame else { return false }
            guard let wanted = track.duration, let length = match.duration else { return true }
            return abs(Double(wanted) - length) <= 5
        }
        for match in same {
            let lines = parse(match.syncedLyrics ?? "")
            if !lines.isEmpty { return .synced(lines) }
        }
        if let text = same.compactMap(\.plainLyrics).first(where: { !$0.isEmpty }) { return .plain(text) }
        return same.contains { $0.instrumental == true } ? .instrumental : .notFound
    }

    // MARK: YouTube

    /// Words that describe the upload rather than the song, removed from the end of a title.
    private static let youtubeSuffixes = ["Official Music Video", "Official Audio", "Official Video",
                                          "Lyric Video", "Lyrics", "Audio", "HD", "HQ"]

    /// "Imagine Dragons - Believer (Official Music Video)" → artist "Imagine Dragons", track "Believer".
    /// Removes everything in () or [], then words like "Official Audio" at the end.
    /// Without " - " the whole title is the track and the artist is left empty.
    static func cleanYouTubeTitle(_ title: String) -> (artist: String, track: String) {
        var text = title.replacing(/\([^)]*\)|\[[^\]]*\]/, with: " ")
        // After " | " usually comes a translation or channel info: "HOUMANI | حــومــانـي".
        if let bar = text.range(of: " | ") { text = String(text[..<bar.lowerBound]) }
        var trimmed = true
        while trimmed {
            trimmed = false
            text = text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-|•–—:")))
            for suffix in youtubeSuffixes {
                let lower = text.lowercased(), word = suffix.lowercased()
                // Whole words only, so a title like "Studio" keeps its "Audio"-looking end.
                if lower == word || lower.hasSuffix(" " + word) {
                    text = String(text.dropLast(suffix.count))
                    trimmed = true
                }
            }
        }
        text = text.replacing(/\s{2,}/, with: " ")
            // Titles often use a long dash between artist and song.
            .replacingOccurrences(of: " – ", with: " - ").replacingOccurrences(of: " — ", with: " - ")
        if let dash = text.range(of: " - ") {
            // Featured artists ("Ft. KAFON") aren't part of the main artist's name.
            let artist = String(text[..<dash.lowerBound])
                .replacing(/(?i)\s+(ft\.?|feat\.?|featuring)\s.*$/, with: "")
                .trimmingCharacters(in: .whitespaces)
            let track = text[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty && !track.isEmpty { return (artist, track) }
        }
        return ("", text)
    }

    /// What to search LRCLIB for. A downloaded YouTube song that was identified on Deezer
    /// has the real artist and album, so its artist is used when the title has none.
    private static func youtubeQuery(_ track: Track) -> (artist: String, track: String) {
        let cleaned = cleanYouTubeTitle(track.displayName)
        if cleaned.artist.isEmpty && track.album != "YouTube" && !track.album.isEmpty {
            return (track.displayArtist, cleaned.track)
        }
        return cleaned
    }

    /// Two levels, since YouTube uploads often have intros or outros:
    /// within 2 seconds the timed lyrics follow the music; within 20 seconds they would drift,
    /// so the words are shown as plain text instead. The artist, when known, must match too.
    private static func bestForYouTube(_ matches: [Match], for track: Track) -> State {
        let artist = youtubeQuery(track).artist.lowercased()
        let sameArtist = matches.filter { match in
            guard !artist.isEmpty else { return true }
            let theirs = (match.artistName ?? "").lowercased()
            return !theirs.isEmpty && (theirs.contains(artist) || artist.contains(theirs))
        }
        func within(_ seconds: Double) -> [Match] {
            sameArtist.filter { match in
                guard let wanted = track.duration, let length = match.duration else { return true }
                return abs(Double(wanted) - length) <= seconds
            }
        }
        let close = within(2)
        for match in close {
            let lines = parse(match.syncedLyrics ?? "")
            if !lines.isEmpty { return .synced(lines) }
        }
        let near = within(20)
        // Plain words, or timed lyrics with their times removed.
        let words = near.compactMap { match -> String? in
            if let plain = match.plainLyrics, !plain.isEmpty { return plain }
            let lines = parse(match.syncedLyrics ?? "")
            return lines.isEmpty ? nil : lines.map(\.text).joined(separator: "\n")
        }
        if let text = words.first { return .plain(text) }
        return near.contains { $0.instrumental == true } ? .instrumental : .notFound
    }

    /// Reads lines such as "[01:23.45] words".
    static func parse(_ text: String) -> [Line] {
        text.split(whereSeparator: \.isNewline).enumerated().compactMap { index, line in
            guard let match = line.firstMatch(of: /^\[(\d+):(\d+(?:\.\d+)?)\]\s*(.*)$/),
                  let minutes = Double(match.1), let seconds = Double(match.2) else { return nil }
            return Line(id: index, time: minutes * 60 + seconds, text: String(match.3))
        }
    }
}

/// Shows only the line being sung, and moves on with the song.
struct CurrentLyric: View {
    let track: Track?
    @ObservedObject var progress: PlaybackProgress
    @ObservedObject private var store = LyricsStore.shared
    @ObservedObject private var translator = LyricsTranslator.shared
    @ObservedObject private var connection = Connectivity.shared
    // Watched so the line updates when translation is switched on or off.
    @AppStorage("translateLyrics") private var translates = false
    @AppStorage("lyricsLanguage") private var language = ""

    var body: some View {
        ZStack {
            if let line {
                VStack(spacing: 1) {
                    Text(line.text.isEmpty ? "♪" : line.text)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(translatedLine == nil ? 2 : 1)
                        .minimumScaleFactor(0.8)
                    if let translatedLine {
                        Text(translatedLine)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .multilineTextAlignment(.center)
                .id(line.id)
                .transition(.push(from: .bottom).combined(with: .opacity))
            } else {
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(.easeInOut(duration: 0.3), value: line?.id)
        .task(id: "\(track?.id ?? "")|\(connection.reconnects)") {
            if let track { await store.load(track) }
        }
        .modifier(LyricsTranslationRunner(track: track))
    }

    /// The translation of the line being sung, when translation is on.
    private var translatedLine: String? {
        guard let track, let line, line.id >= 0,
              case .synced(let lines) = store.states[track.id],
              let index = lines.firstIndex(where: { $0.id == line.id }) else { return nil }
        return translator.line(index, of: track)
    }

    private var line: LyricsStore.Line? {
        guard let track, case .synced(let lines) = store.states[track.id] else { return nil }
        // Before the first line, show a note until the singing starts.
        return lines.last { $0.time <= progress.currentTime + 0.3 } ?? LyricsStore.Line(id: -1, time: 0, text: "")
    }

    private var message: String {
        guard let track else { return "No lyrics for this song" }
        switch store.states[track.id] {
        case .loading, nil: return "Finding lyrics…"
        case .instrumental: return "Instrumental"
        case .failed: return connection.isOnline ? "Couldn’t load lyrics" : "Lyrics will load when you’re online"
        case .plain: return "No timed lyrics for this song"
        case .notFound, .synced:
            return track.source == .youtube ? "No lyrics found for this YouTube version" : "No lyrics found for this song"
        }
    }
}
