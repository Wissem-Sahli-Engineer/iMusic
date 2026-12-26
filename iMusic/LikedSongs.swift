import SwiftUI
import Combine

/// Songs the person marked with a heart, saved between launches.
final class LikedSongs: ObservableObject {
    static let shared = LikedSongs()
    private static let key = "likedSongs"

    /// Newest first.
    @Published private(set) var tracks: [Track]

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        tracks = ((try? JSONDecoder().decode([Saved].self, from: data)) ?? []).compactMap(\.track)
    }

    /// The form a song is stored in.
    private struct Saved: Codable {
        let id, title, artist, album, audio, source: String
        let image: String?
        let duration: Int?

        init(_ track: Track) {
            id = track.id; title = track.title; artist = track.artist; album = track.album
            audio = track.audio; source = track.source.rawValue
            image = track.image; duration = track.duration
        }

        var track: Track? {
            TrackSource(rawValue: source).map {
                Track(id: id, title: title, artist: artist, album: album, image: image,
                      audio: audio, duration: duration, source: $0)
            }
        }
    }

    func contains(_ track: Track) -> Bool {
        tracks.contains { $0.id == track.id }
    }

    func toggle(_ track: Track) {
        if contains(track) {
            tracks.removeAll { $0.id == track.id }
        } else {
            tracks.insert(track, at: 0)
        }
        if let data = try? JSONEncoder().encode(tracks.map { Saved($0) }) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

struct LikeButton: View {
    let track: Track
    @ObservedObject private var liked = LikedSongs.shared

    var body: some View {
        let isLiked = liked.contains(track)
        Button { liked.toggle(track) } label: {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .font(.system(size: 13))
                .foregroundStyle(isLiked ? Color.musicAccent : .secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isLiked ? "Remove from Liked Songs" : "Add to Liked Songs")
        .accessibilityLabel(isLiked ? "Unlike \(track.displayName)" : "Like \(track.displayName)")
    }
}

struct LikedSongsPage: View {
    @ObservedObject private var liked = LikedSongs.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                CollectionHeader(
                    title: "Liked Songs", icon: "heart.fill",
                    gradient: LinearGradient(colors: [.musicAccent, .purple],
                                             startPoint: .topLeading, endPoint: .bottomTrailing),
                    subtitle: liked.tracks.count == 1 ? "1 song" : "\(liked.tracks.count) songs",
                    tracks: liked.tracks,
                    canDownloadAll: true
                )
                if liked.tracks.isEmpty {
                    ContentUnavailableView("No Liked Songs Yet", systemImage: "heart",
                                           description: Text("Click the heart next to a song to keep it here."))
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    SongList(tracks: liked.tracks)
                }
            }
            .padding(28)
        }
    }
}
