import Foundation

/// Searches Deezer's catalog through SayaMusicAPI.
/// Deezer only gives 30-second previews, so to play or download a Deezer song
/// the app looks for the same song on Zade and uses the full version from there.
enum DeezerService {
    static let baseURL = "https://sayamusicapi.sayaproject-mailflow.workers.dev/v1/deezer"

    static func search(query: String, limit: Int = 25) async throws -> [Track] {
        var components = URLComponents(string: "\(baseURL)/search/tracks")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = components?.url else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(Response.self, from: data)
        return response.data.data.filter { $0.readable ?? true }.map(\.track)
    }

    // MARK: Full version from Zade

    /// Zade stream URLs already found for Deezer songs, keyed by track ID.
    @MainActor private static var fullVersions: [String: String] = [:]

    /// The full-length stream of a Deezer song, found on Zade by title, artist and length.
    /// Returns nil if Zade doesn't have it.
    @MainActor static func fullVersionURL(of track: Track) async -> String? {
        if let known = fullVersions[track.id] { return known }
        let query = "\(baseTitle(track.displayName)) \(track.displayArtist)"
        guard let candidates = try? await ZadeService.search(query: query, limit: 10) else { return nil }
        guard let match = candidates.first(where: { isSameSong($0, track) }) else { return nil }
        fullVersions[track.id] = match.audio
        return match.audio
    }

    /// Same title (ignoring things like "(feat. …)"), shared artist and about the same length.
    private static func isSameSong(_ zade: Track, _ deezer: Track) -> Bool {
        guard baseTitle(zade.displayName) == baseTitle(deezer.displayName) else { return false }
        // A remix or live version must not stand in for the original, or the other way round.
        let versions = ["remix", "live", "acoustic", "instrumental", "mix", "edit", "cover", "slowed", "reverb", "sped"]
        let zadeTitle = zade.displayName.lowercased(), deezerTitle = deezer.displayName.lowercased()
        guard versions.allSatisfy({ zadeTitle.contains($0) == deezerTitle.contains($0) }) else { return false }
        let artist = deezer.displayArtist.lowercased()
        guard zade.displayArtist.lowercased().contains(artist) || artist.contains(zade.displayArtist.lowercased())
        else { return false }
        if let a = zade.duration, let b = deezer.duration { return abs(a - b) <= 6 }
        return true
    }

    /// "Believer (Live/Acoustic)" → "believer"
    private static func baseTitle(_ title: String) -> String {
        let cut = title.firstIndex { $0 == "(" || $0 == "[" } ?? title.endIndex
        return title[..<cut].trimmingCharacters(in: .whitespaces).lowercased()
    }

    // MARK: Response

    private struct Response: Decodable {
        let data: Page
        struct Page: Decodable { let data: [Song] }
    }

    private struct Song: Decodable {
        let id: Int
        let title: String
        let duration: Int?
        let preview: String?
        let readable: Bool?
        let artist: Artist
        let album: Album?

        struct Artist: Decodable { let name: String }
        struct Album: Decodable {
            let title: String?
            let cover_big: String?
            let cover_medium: String?
        }

        var track: Track {
            Track(id: "deezer-\(id)", title: title, artist: artist.name, album: album?.title ?? "",
                  image: album?.cover_big ?? album?.cover_medium, audio: preview ?? "",
                  duration: duration, source: .deezer)
        }
    }
}
