import Foundation

/// Where a song comes from. Zade is the main source; Jamendo and YouTube are backups.
nonisolated enum TrackSource: String, Hashable, Codable {
    case zade, deezer, jamendo, youtube
    /// A file from the person's Mac; see MyMusic.
    case file

    var label: String {
        switch self {
        case .zade: "Zade"
        case .deezer: "Deezer"
        case .jamendo: "Jamendo"
        case .youtube: "YouTube"
        case .file: "My Music"
        }
    }
}

/// One song as shown in the app, whatever service it came from.
nonisolated struct Track: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let image: String?
    /// Stream URL for Zade and Jamendo; the video ID for YouTube; a file name for My Music.
    let audio: String
    let duration: Int?
    let source: TrackSource

    // Services send some characters HTML-encoded, such as &quot;. These are for display.
    var displayName: String { Self.plain(title) }
    var displayArtist: String { Self.plain(artist) }
    var displayAlbum: String { Self.plain(album) }

    private static func plain(_ text: String) -> String {
        [("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}

extension Array where Element == Track {
    /// Drops repeats of the same song (same title and artist), keeping the first.
    func uniqued() -> [Track] {
        var seen = Set<String>()
        return filter { seen.insert("\($0.title.lowercased())|\($0.artist.lowercased())").inserted }
    }
}

// MARK: Zade

struct ZadeSong: Codable {
    let id: String?
    let title: String
    let artist: String
    let album: String?
    let image: String?
    let stream_url: String
    /// Sent as text such as "3:32".
    let duration: String?

    var track: Track {
        Track(id: "zade-" + (id ?? stream_url), title: title, artist: artist, album: album ?? "",
              image: image, audio: stream_url, duration: Self.seconds(duration), source: .zade)
    }

    /// Turns "m:ss" or "h:mm:ss" into seconds.
    private static func seconds(_ text: String?) -> Int? {
        guard let parts = text?.split(separator: ":").compactMap({ Int($0) }), !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}

// The Zade API returns songs directly as an array under "data".
struct ZadeResponse: Codable { let data: [ZadeSong] }

// MARK: Jamendo

struct JamendoTrack: Codable {
    let id: String?
    let name: String
    let artist_name: String
    let image: String?
    let audio: String
    let album_name: String?
    let duration: Int?

    var track: Track {
        Track(id: "jamendo-" + (id ?? audio), title: name, artist: artist_name, album: album_name ?? "",
              image: image, audio: audio, duration: duration, source: .jamendo)
    }
}

struct JamendoResponse: Codable { let results: [JamendoTrack] }
