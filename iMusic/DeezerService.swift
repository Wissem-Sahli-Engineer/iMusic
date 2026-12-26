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
        let response = try await ServiceStatus.track(.deezer) {
            let (data, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode(Response.self, from: data)
        }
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

    // MARK: Full version from YouTube

    /// YouTube videos already found for Deezer songs, keyed by track ID.
    @MainActor private static var youtubeVersions: [String: YouTubeCandidate] = [:]

    /// For songs Zade doesn't have: the YouTube upload of the same song, found with yt-dlp.
    /// It must mention the title, be the same version (no live or remix unless the song is one)
    /// and last within 15 seconds of the Deezer song; the closest length wins.
    @MainActor static func youtubeVersion(of track: Track) async -> YouTubeCandidate? {
        if let known = youtubeVersions[track.id] { return known }
        let title = baseTitle(track.displayName)
        guard !title.isEmpty,
              let candidates = try? await YouTubeService.searchCandidates(query: "\(track.displayArtist) \(title)")
        else { return nil }
        let name = track.displayName.lowercased()
        let versions = ["remix", "live", "acoustic", "instrumental", "cover", "slowed", "reverb", "sped", "karaoke", "8d"]
        let fits = candidates.filter { video in
            let upload = video.title.lowercased()
            guard upload.contains(title), versions.allSatisfy({ !upload.contains($0) || name.contains($0) })
            else { return false }
            guard let wanted = track.duration else { return true }
            return abs(video.duration - wanted) <= 15
        }
        let best = fits.min { abs($0.duration - (track.duration ?? 0)) < abs($1.duration - (track.duration ?? 0)) }
        if let best { youtubeVersions[track.id] = best }
        return best
    }

    // MARK: Identifying YouTube downloads

    /// The real song behind a YouTube upload, for its title, artist, album and cover.
    /// Needs the same title and artist, the same version (a live or remix upload only
    /// matches a live or remix song) and a length within 20 seconds, since videos often
    /// have intros. Among close lengths, Deezer's own ranking wins, which favours the
    /// original album over compilations. Nil when nothing fits.
    static func identify(artist: String, title: String, youtubeTitle: String, duration: Int) async -> Track? {
        guard !artist.isEmpty, !title.isEmpty,
              let results = try? await search(query: "\(artist) \(title)", limit: 15) else { return nil }
        let wantedTitle = baseTitle(title), wantedArtist = artist.lowercased()
        let upload = youtubeTitle.lowercased()
        let versions = ["remix", "live", "acoustic", "instrumental", "cover", "slowed", "reverb", "sped", "edit"]
        let fits = results.enumerated().filter { _, song in
            let theirs = song.displayArtist.lowercased(), name = song.displayName.lowercased()
            guard baseTitle(song.displayName) == wantedTitle,
                  theirs.contains(wantedArtist) || wantedArtist.contains(theirs),
                  versions.allSatisfy({ name.contains($0) == upload.contains($0) }) else { return false }
            return abs((song.duration ?? duration) - duration) <= 20
        }
        // Lengths in 5-second steps first, then Deezer's order.
        return fits.min { a, b in
            let stepA = abs((a.element.duration ?? duration) - duration) / 5
            let stepB = abs((b.element.duration ?? duration) - duration) / 5
            return stepA != stepB ? stepA < stepB : a.offset < b.offset
        }?.element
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
