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
}

struct JamendoResponse: Codable { let results: [JamendoTrack] }
