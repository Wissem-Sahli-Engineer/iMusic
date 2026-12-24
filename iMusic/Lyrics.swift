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

struct LyricsView: View {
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
            case .synced(let lines): synced(lines)
            case .plain(let text):
                ScrollView {
                    Text(text)
                        .font(.system(size: 14, weight: .medium))
                        .lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
                .scrollIndicators(.never)
            case .instrumental: message("Instrumental", "pianokeys")
            case .notFound: message("No lyrics found for this song", "quote.bubble")
            case .failed:
                VStack(spacing: 8) {
                    message("Couldn’t load lyrics", "wifi.exclamationmark")
                    Button("Try Again") { Task { await store.load(track) } }.controlSize(.small)
                }
            case .loading, nil: ProgressView().controlSize(.small)
            }
        } else {
            message("No lyrics for this song", "quote.bubble")
        }
    }

    private func synced(_ lines: [LyricsStore.Line]) -> some View {
        let current = lines.last { $0.time <= progress.currentTime + 0.3 }?.id
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(lines) { line in
                        Button { PlayerManager.shared.seek(to: line.time) } label: {
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.primary.opacity(line.id == current ? 1 : 0.35))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    }
                }
                .padding(.vertical, 60)
            }
            .scrollIndicators(.never)
            .onChange(of: current, initial: true) {
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(current ?? lines.first?.id, anchor: .center) }
            }
        }
    }

    private func message(_ text: String, _ icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 20))
            Text(text).font(.system(size: 12))
        }
        .foregroundStyle(.secondary)
    }
}
