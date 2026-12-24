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
        states[track.id] = .loading
        var parts = URLComponents(string: "https://lrclib.net/api/search")!
        parts.queryItems = [URLQueryItem(name: "track_name", value: Self.searchTitle(track)),
                            URLQueryItem(name: "artist_name", value: track.displayArtist)]
        // Unstructured, so that closing the lyrics does not cancel the request.
        let url = parts.url!
        let result = await Task { try await URLSession.shared.data(from: url) }.result
        guard case .success(let (data, response)) = result,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let matches = try? JSONDecoder().decode([Match].self, from: data) else {
            states[track.id] = .failed
            return
        }
        states[track.id] = Self.best(matches, for: track)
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

    var body: some View {
        ZStack {
            if let line {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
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
        .task(id: track?.id) {
            if let track { await store.load(track) }
        }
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
        case .failed: return "Couldn’t load lyrics"
        case .plain: return "No timed lyrics for this song"
        case .notFound, .synced: return "No lyrics found for this song"
        }
    }
}
