import Foundation

struct ZadeSong: Codable, Identifiable {
    var id: String { stream_url }
    let title: String
    let artist: String
    let image: String?
    let stream_url: String
}

// The Zade API returns songs directly as an array under "data".
struct ZadeResponse: Codable { let data: [ZadeSong] }

struct JamendoTrack: Codable, Identifiable {
    var id: String { audio }
    let name: String
    let artist_name: String
    let image: String?
    let audio: String
    // Shown in the song list; optional so older responses still decode.
    var album_name: String? = nil
    var duration: Int? = nil
}

struct JamendoResponse: Codable { let results: [JamendoTrack] }

// Jamendo sends some characters HTML-encoded, such as &quot;. These are for display.
extension JamendoTrack {
    var displayName: String { Self.plain(name) }
    var displayArtist: String { Self.plain(artist_name) }
    var displayAlbum: String { Self.plain(album_name ?? "") }

    private static func plain(_ text: String) -> String {
        [("&quot;", "\""), ("&#039;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
