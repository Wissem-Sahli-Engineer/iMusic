import SwiftUI
import Combine

/// Deezer's free public API: no key or account needed. It allows about 50 requests
/// every 5 seconds, so requests here are spaced out a little.
enum DeezerPublic {
    static let baseURL = "https://api.deezer.com"

    struct Song: Decodable {
        let id: Int
        let title: String
        let duration: Int?
        let rank: Int?
        let preview: String?
        let readable: Bool?
        let artist: Artist
        let album: Album?

        struct Artist: Decodable { let id: Int; let name: String }
        struct Album: Decodable {
            let title: String?
            let cover_big: String?
            let cover_medium: String?
        }

        /// Same ID form as Deezer songs from search, so likes, downloads and playback all match up.
        var track: Track {
            Track(id: "deezer-\(id)", title: title, artist: artist.name, album: album?.title ?? "",
                  image: album?.cover_big ?? album?.cover_medium, audio: preview ?? "",
                  duration: duration, source: .deezer)
        }
    }

    struct ArtistInfo: Decodable { let id: Int; let name: String }
    private struct Page<Item: Decodable>: Decodable { let data: [Item] }

    private static var nextSlot = Date.distantPast

    private static func get(_ path: String, _ query: [String: String] = [:]) async -> Data? {
        var parts = URLComponents(string: baseURL + path)
        if !query.isEmpty { parts?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts?.url else { return nil }
        // At most about 8 requests a second.
        let wait = nextSlot.timeIntervalSinceNow
        nextSlot = max(Date(), nextSlot).addingTimeInterval(0.12)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        return try? await URLSession.shared.data(from: url).0
    }

    private static func list<Item: Decodable>(_ path: String, _ query: [String: String] = [:]) async -> [Item] {
        guard let data = await get(path, query) else { return [] }
        return (try? JSONDecoder().decode(Page<Item>.self, from: data))?.data ?? []
    }

    static func search(_ text: String, limit: Int = 10) async -> [Song] {
        await list("/search", ["q": text, "limit": String(limit)])
    }
    static func related(to artistID: Int, limit: Int = 6) async -> [ArtistInfo] {
        await list("/artist/\(artistID)/related", ["limit": String(limit)])
    }
    static func topSongs(of artistID: Int, limit: Int = 5) async -> [Song] {
        await list("/artist/\(artistID)/top", ["limit": String(limit)])
    }
    /// A mix of songs by the artist and similar artists, made by Deezer.
    static func radio(of artistID: Int, limit: Int = 25) async -> [Song] {
        await list("/artist/\(artistID)/radio", ["limit": String(limit)])
    }

    /// The Deezer song for a song from any source: by ID for Deezer songs, otherwise by title and artist.
    static func find(_ track: Track) async -> Song? {
        if track.source == .deezer, let id = Int(track.id.replacingOccurrences(of: "deezer-", with: "")),
           let data = await get("/track/\(id)"), let song = try? JSONDecoder().decode(Song.self, from: data) {
            return song
        }
        var (artist, title) = (track.displayArtist, track.displayName)
        if track.source == .youtube {
            let cleaned = LyricsStore.cleanYouTubeTitle(title)
            title = cleaned.track
            if !cleaned.artist.isEmpty { artist = cleaned.artist }
        }
        guard !title.isEmpty else { return nil }
        let wantedArtist = artist.lowercased(), wantedTitle = Recommender.base(title)
        let results = await search("\(artist) \(wantedTitle)", limit: 10)
        return results.first { song in
            let theirs = song.artist.name.lowercased()
            let sameArtist = !wantedArtist.isEmpty && (theirs.contains(wantedArtist) || wantedArtist.contains(theirs))
            let base = Recommender.base(song.title)
            return sameArtist && (base == wantedTitle || base.hasPrefix(wantedTitle) || wantedTitle.hasPrefix(base))
        }
    }
}

/// Picks songs for the person from three things:
/// 1. their taste: what they play (recent plays count more), like and skip, kept on this Mac;
/// 2. Deezer's free data on similar artists and artist radios, to find songs they haven't heard;
/// 3. how songs sound (AcousticFeatures), so picks sound like the songs they love most.
final class Recommender: ObservableObject {
    static let shared = Recommender()

    enum Status: Equatable {
        case idle
        case working(String)
        case ready
        /// Not enough plays or likes yet.
        case needsListening
        case failed
    }

    struct BecauseShelf: Codable {
        let seed: Track
        let tracks: [Track]
    }

    @Published private(set) var forYou: [Track] = []
    @Published private(set) var because: BecauseShelf?
    @Published private(set) var status = Status.idle
    private var updated: Date?
    private var similarCache: [String: [Track]] = [:]

    private struct Saved: Codable {
        let date: Date
        let tracks: [Track]
        let because: BecauseShelf?
    }

    private var reconnected: AnyCancellable?

    private init() {
        // Back online after a failed refresh: try again by itself.
        reconnected = Connectivity.shared.$reconnects.dropFirst().sink { [weak self] _ in
            Task { @MainActor in
                guard let self, self.status == .failed else { return }
                await self.refresh()
            }
        }
        if let data = UserDefaults.standard.data(forKey: "forYou"),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            forYou = saved.tracks
            because = saved.because
            updated = saved.date
            status = forYou.isEmpty ? .idle : .ready
        }
    }

    /// New picks once a day.
    func refreshIfNeeded() {
        if case .working = status { return }
        if let updated, Calendar.current.isDateInToday(updated), !forYou.isEmpty { return }
        Task { await refresh() }
    }

    // MARK: Taste

    private struct Seed {
        let track: Track
        let weight: Double
    }

    /// Songs the person loves most, and how much they like each artist.
    private func taste() -> (seeds: [Seed], artists: [String: Double]) {
        var weights: [String: (track: Track, weight: Double)] = [:]
        for entry in PlayHistory.shared.entries {
            let days = max(Date().timeIntervalSince(entry.last) / 86_400, 0)
            // A play counts half as much after a month.
            let weight = Double(entry.count) * pow(0.5, days / 30)
            weights[entry.track.id] = (entry.track, weight)
        }
        for track in LikedSongs.shared.tracks {
            weights[track.id, default: (track, 0)].weight += 3
        }
        var artists: [String: Double] = [:]
        for (track, weight) in weights.values where Self.hasArtist(track) {
            artists[track.displayArtist.lowercased(), default: 0] += weight
        }
        for (artist, count) in PlayHistory.shared.skips where artists[artist] != nil {
            artists[artist] = max(artists[artist, default: 0] - Double(count), 0)
        }
        // The best songs, at most two per artist, so one artist can't take over.
        var perArtist: [String: Int] = [:]
        let seeds = weights.values.sorted { $0.weight > $1.weight }.filter { item in
            guard Self.hasArtist(item.track) else { return false }
            let artist = item.track.displayArtist.lowercased()
            perArtist[artist, default: 0] += 1
            return perArtist[artist]! <= 2
        }
        .prefix(8).map { Seed(track: $0.track, weight: $0.weight) }
        return (seeds, artists)
    }

    private static func hasArtist(_ track: Track) -> Bool {
        let artist = track.displayArtist
        return !artist.isEmpty && artist != "Unknown Artist"
    }

    // MARK: For You

    private struct Candidate {
        let song: DeezerPublic.Song
        /// How much the person is likely to enjoy this artist, 0 to 1.
        var affinity: Double
        /// By an artist they already listen to.
        var familiar: Bool
    }

    func refresh() async {
        if case .working = status { return }
        let (seeds, artistScores) = taste()
        guard !seeds.isEmpty else {
            forYou = []
            because = nil
            status = .needsListening
            return
        }
        status = .working("Learning your taste…")
        let bestScore = max(artistScores.values.max() ?? 1, 0.001)

        // 1. The person's favourite songs on Deezer, for their artists and sound.
        var found: [(seed: Seed, song: DeezerPublic.Song)] = []
        for seed in seeds {
            if let song = await DeezerPublic.find(seed.track) { found.append((seed, song)) }
        }
        guard !found.isEmpty else {
            status = forYou.isEmpty ? .failed : .ready
            return
        }

        // 2. Songs they might like: more by their artists, and by similar artists.
        status = .working("Finding new songs…")
        var artistIDs: [(id: Int, name: String, affinity: Double)] = []
        for (_, song) in found where !artistIDs.contains(where: { $0.id == song.artist.id }) {
            let score = artistScores[song.artist.name.lowercased()] ?? artistScores.values.max() ?? 0
            artistIDs.append((song.artist.id, song.artist.name, score / bestScore))
        }
        artistIDs.sort { $0.affinity > $1.affinity }
        let knownArtists = Set(artistScores.keys)

        var candidates: [Int: Candidate] = [:]
        func add(_ songs: [DeezerPublic.Song], affinity: Double) {
            for song in songs {
                let familiar = knownArtists.contains(song.artist.name.lowercased())
                if var old = candidates[song.id] {
                    old.affinity = max(old.affinity, affinity)
                    candidates[song.id] = old
                } else {
                    candidates[song.id] = Candidate(song: song, affinity: affinity, familiar: familiar)
                }
            }
        }
        for artist in artistIDs.prefix(3) {
            add(await DeezerPublic.topSongs(of: artist.id, limit: 8), affinity: artist.affinity)
        }
        for artist in artistIDs.prefix(4) {
            let related = await DeezerPublic.related(to: artist.id, limit: 6)
                .filter { !knownArtists.contains($0.name.lowercased()) }.prefix(3)
            for (index, other) in related.enumerated() {
                add(await DeezerPublic.topSongs(of: other.id, limit: 4),
                    affinity: 0.6 * artist.affinity * (1 - 0.1 * Double(index)))
            }
        }
        for artist in artistIDs.prefix(2) {
            add(await DeezerPublic.radio(of: artist.id, limit: 20), affinity: 0.45 * max(artist.affinity, 0.5))
        }

        // 3. Leave out what they already know, alternate versions and repeats.
        let heard = Set((PlayHistory.shared.entries.map(\.track) + LikedSongs.shared.tracks).map(Self.key))
        var seen = Set<String>()
        let fresh = candidates.values.filter { candidate in
            let track = candidate.song.track
            return candidate.song.readable ?? true && !(candidate.song.preview ?? "").isEmpty
                && !Self.isAlternateVersion(track.displayName)
                && !heard.contains(Self.key(track)) && seen.insert(Self.key(track)).inserted
        }
        let maxRank = Double(fresh.compactMap(\.song.rank).max() ?? 1)
        func popularity(_ song: DeezerPublic.Song) -> Double {
            log(Double(song.rank ?? 0) + 1) / log(maxRank + 1)
        }
        // Only the most likely ones are listened to, to save time and data.
        let shortlist = fresh.sorted { 0.6 * $0.affinity + 0.4 * popularity($0.song) > 0.6 * $1.affinity + 0.4 * popularity($1.song) }
            .prefix(45)

        // 4. How everything sounds, compared with the sound of their favourites.
        status = .working("Listening to songs…")
        let toMeasure = (found.map(\.song) + shortlist.map(\.song)).map { (id: String($0.id), preview: $0.preview ?? "") }
        let features = await AcousticAnalyzer.features(of: toMeasure)
        let normalize = AcousticAnalyzer.normalizer(for: Array(features.values))
        let centre = AcousticAnalyzer.centre(found.compactMap { item in
            features[String(item.song.id)].map { (normalize($0.vector), Float(item.seed.weight)) }
        })
        func sound(_ song: DeezerPublic.Song) -> Double {
            guard let centre, let measured = features[String(song.id)] else { return 0.35 }
            return Double(AcousticAnalyzer.similarity(normalize(measured.vector), centre))
        }

        // 5. Sound counts most, then taste, then how popular the song is.
        let ranked = shortlist.map { candidate in
            (candidate, 0.5 * sound(candidate.song) + 0.3 * candidate.affinity + 0.2 * popularity(candidate.song))
        }
        .sorted { $0.1 > $1.1 }.map(\.0)
        forYou = Self.mix(ranked, count: 24)

        // 6. Songs like the one most recently liked.
        if let liked = LikedSongs.shared.tracks.first {
            let similar = await similar(to: liked, avoiding: Set(forYou.map(\.id)))
            because = similar.count >= 4 ? BecauseShelf(seed: liked, tracks: similar) : nil
        } else {
            because = nil
        }

        updated = .now
        status = forYou.isEmpty ? .failed : .ready
        if let data = try? JSONEncoder().encode(Saved(date: .now, tracks: forYou, because: because)) {
            UserDefaults.standard.set(data, forKey: "forYou")
        }
    }

    /// About 70% by artists they know and 30% new ones, at most two songs per artist,
    /// with a new artist every third song.
    private static func mix(_ ranked: [Candidate], count: Int) -> [Track] {
        var perArtist: [Int: Int] = [:]
        let allowed = ranked.filter { candidate in
            perArtist[candidate.song.artist.id, default: 0] += 1
            return perArtist[candidate.song.artist.id]! <= 2
        }
        var familiar = allowed.filter(\.familiar)[...], new = allowed.filter { !$0.familiar }[...]
        var result: [Track] = []
        while result.count < count, !(familiar.isEmpty && new.isEmpty) {
            let wantsNew = result.count % 3 == 2
            if let next = (wantsNew ? new.popFirst() : familiar.popFirst()) ?? familiar.popFirst() ?? new.popFirst() {
                result.append(next.song.track)
            }
        }
        return result
    }

    // MARK: Similar songs

    /// Songs that sound like this one, for autoplay and "Because you liked".
    /// Taken from Deezer's radio of its artist and from similar artists, then ranked by sound.
    func similar(to track: Track, avoiding: Set<String> = []) async -> [Track] {
        if let known = similarCache[track.id] { return known.filter { !avoiding.contains($0.id) } }
        guard let seed = await DeezerPublic.find(track) else { return [] }

        var pool = await DeezerPublic.radio(of: seed.artist.id, limit: 25)
        pool += await DeezerPublic.topSongs(of: seed.artist.id, limit: 5)
        for other in await DeezerPublic.related(to: seed.artist.id, limit: 4) {
            pool += await DeezerPublic.topSongs(of: other.id, limit: 3)
        }

        let recent = Set(PlayHistory.shared.entries.prefix(30).map { Self.key($0.track) })
        let seedKey = Self.key(seed.track)
        var seen = Set<String>()
        let fresh = pool.filter { song in
            let key = Self.key(song.track)
            return song.id != seed.id && key != seedKey && !recent.contains(key)
                && song.readable ?? true && !(song.preview ?? "").isEmpty
                && !Self.isAlternateVersion(song.title) && seen.insert(key).inserted
        }
        .prefix(40)

        let features = await AcousticAnalyzer.features(of: ([seed] + fresh).map { (String($0.id), $0.preview ?? "") })
        let normalize = AcousticAnalyzer.normalizer(for: Array(features.values))
        let target = features[String(seed.id)].map { normalize($0.vector) }
        let maxRank = Double(fresh.compactMap(\.rank).max() ?? 1)
        let scored = fresh.map { song -> (DeezerPublic.Song, Double) in
            let sound = target.flatMap { target in
                features[String(song.id)].map { Double(AcousticAnalyzer.similarity(normalize($0.vector), target)) }
            } ?? 0.35
            let popular = log(Double(song.rank ?? 0) + 1) / log(maxRank + 1)
            // A little variety: other artists are preferred over more of the same one.
            let variety = song.artist.id == seed.artist.id ? 0.6 : 1.0
            return (song, 0.6 * sound + 0.25 * popular + 0.15 * variety)
        }
        var perArtist: [Int: Int] = [:]
        let picks = scored.sorted { $0.1 > $1.1 }.map(\.0).filter { song in
            perArtist[song.artist.id, default: 0] += 1
            return perArtist[song.artist.id]! <= 2
        }
        .prefix(15).map(\.track)
        similarCache[track.id] = Array(picks)
        return picks.filter { !avoiding.contains($0.id) }
    }

    // MARK: Helpers

    /// "Believer (Live)" → "believer"
    static func base(_ title: String) -> String {
        var cut = title.firstIndex { $0 == "(" || $0 == "[" } ?? title.endIndex
        // "Song - Remastered 2011", but not "Anti-Hero".
        if let dash = title.range(of: " - "), dash.lowerBound < cut { cut = dash.lowerBound }
        return title[..<cut].trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The same song from any source has the same key.
    private static func key(_ track: Track) -> String {
        "\(base(track.displayName))|\(track.displayArtist.lowercased())"
    }

    private static func isAlternateVersion(_ title: String) -> Bool {
        let lower = title.lowercased()
        return ["remix", "live", "karaoke", "instrumental", "sped up", "slowed", "8d audio", "acapella"].contains { lower.contains($0) }
    }
}

/// "For You" and "Because you liked …" at the top of Home.
struct RecommendationShelves: View {
    @ObservedObject private var recommender = Recommender.shared
    @ObservedObject private var connection = Connectivity.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 12) {
                header.padding(.horizontal, 28)
                content
            }
            if let because = recommender.because {
                SongShelf(title: "Because you liked “\(because.seed.displayName)”", tracks: because.tracks)
            }
        }
        .task { recommender.refreshIfNeeded() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("For You").font(.system(size: 19, weight: .bold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if case .working = recommender.status {
                ProgressView().controlSize(.small)
            } else if recommender.status != .needsListening, connection.isOnline {
                Button { Task { await recommender.refresh() } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("New Picks")
                .accessibilityLabel("Refresh For You")
            }
        }
    }

    private var subtitle: String {
        if !connection.isOnline {
            return recommender.forYou.isEmpty ? "You’re offline. Picks for you will appear when you’re back online."
                                              : "You’re offline. New picks will load when you’re back online."
        }
        return switch recommender.status {
        case .working(let step): step
        case .failed: "Couldn’t make picks right now. Click ↻ to try again."
        case .needsListening: "Play and like a few songs, and picks made for you will appear here."
        default: "New every day, from what you play and like, and how it sounds."
        }
    }

    @ViewBuilder private var content: some View {
        if recommender.forYou.isEmpty, !connection.isOnline {
            OfflineShelf()
        } else if !recommender.forYou.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(recommender.forYou) { TrackCard(track: $0, tracks: recommender.forYou) }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 6)
            }
            .frame(height: 222)
        }
    }
}
