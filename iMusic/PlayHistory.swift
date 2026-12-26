import SwiftUI
import Combine

/// Remembers what was played, on this Mac only, for Recently Played and Most Played.
final class PlayHistory: ObservableObject {
    static let shared = PlayHistory()
    private static let key = "playHistory"
    private static let limit = 500

    struct Entry: Codable {
        var track: Track
        var count: Int
        var last: Date
    }

    @Published private(set) var entries: [Entry] = []

    /// One listen: what, when and for how long. Used for listening stats.
    nonisolated struct Play: Codable, Sendable {
        let trackID: String
        let title: String
        let artist: String
        let image: String?
        let date: Date
        let seconds: Int
    }
    @Published private(set) var plays: [Play] = []
    /// The song whose listening time is being counted.
    private var listening: Track?
    nonisolated private static let playsFile: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "iMusic", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "Plays.json")
    }()
    /// Times each artist (lowercased) was skipped within the first 30 seconds.
    @Published private(set) var skips: [String: Int] = [:]
    /// The song playing before the current one, to notice skips.
    private var lastTrack: Track?
    private var isCounted = false
    /// Seconds of the current song really played, so jumping ahead does not count.
    private var heard = 0.0
    private var lastTime = 0.0
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        skips = UserDefaults.standard.dictionary(forKey: "skippedArtists") as? [String: Int] ?? [:]
        if let data = try? Data(contentsOf: Self.playsFile) {
            plays = (try? JSONDecoder().decode([Play].self, from: data)) ?? []
        } else {
            // First run with stats: estimate from the play counts kept so far.
            plays = entries.flatMap { entry in
                Array(repeating: Play(trackID: entry.track.id, title: entry.track.displayName,
                                      artist: entry.track.displayArtist, image: entry.track.image,
                                      date: entry.last, seconds: min(entry.track.duration ?? 180, 600)),
                      count: entry.count)
            }
            .sorted { $0.date < $1.date }
            savePlays()
        }
    }

    private func savePlays() {
        let plays = plays
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(plays) { try? data.write(to: Self.playsFile, options: .atomic) }
        }
    }

    /// Logs the time spent on the song that was playing, if it was more than a few seconds.
    private func logListen() {
        guard let listening, heard >= 10 else { return }
        plays.append(Play(trackID: listening.id, title: listening.displayName, artist: listening.displayArtist,
                          image: listening.image, date: .now, seconds: Int(heard)))
        if plays.count > 50_000 { plays.removeFirst(plays.count - 50_000) }
        savePlays()
    }

    /// Newest first.
    var recent: [Track] { entries.prefix(20).map(\.track) }

    /// Songs played at least twice.
    var mostPlayed: [Track] {
        entries.filter { $0.count > 1 }.sorted { ($0.count, $0.last) > ($1.count, $1.last) }.prefix(20).map(\.track)
    }

    /// The artists played most, best first.
    var topArtists: [String] {
        var counts: [String: Int] = [:]
        for entry in entries { counts[entry.track.displayArtist, default: 0] += entry.count }
        return counts.filter { !$0.key.isEmpty && $0.key != "Unknown Artist" }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    func start() {
        guard cancellables.isEmpty else { return }
        let player = PlayerManager.shared
        player.$currentTrack.removeDuplicates { $0?.id == $1?.id }
            .sink { [weak self] track in
                guard let self else { return }
                noteSkip()
                lastTrack = track
                startOver()
            }
            .store(in: &cancellables)
        player.progress.$currentTime
            .sink { [weak self] time in
                guard let self else { return }
                let step = time - lastTime
                lastTime = time
                if time < 1, step < 0 { startOver() }
                if step > 0, step < 2 { heard += step }
                if !isCounted, let track = player.currentTrack,
                   heard >= min(15, max(Double(track.duration ?? 30) / 2, 5)) {
                    // A song counts once it has really been listened to, not when it is skipped.
                    isCounted = true
                    record(track)
                }
            }
            .store(in: &cancellables)
    }

    /// A song left after a few seconds, but before it counted as played, was skipped.
    private func noteSkip() {
        guard let lastTrack, !isCounted, heard >= 1, heard < 30, (lastTrack.duration ?? 0) > 60 else { return }
        let artist = lastTrack.displayArtist.lowercased()
        guard !artist.isEmpty else { return }
        skips[artist, default: 0] += 1
        UserDefaults.standard.set(skips, forKey: "skippedArtists")
    }

    private func startOver() {
        logListen()
        listening = PlayerManager.shared.currentTrack
        isCounted = false
        heard = 0
    }

    func record(_ track: Track, date: Date = .now) {
        let old = entries.firstIndex { $0.track.id == track.id }.map { entries.remove(at: $0) }
        entries.insert(Entry(track: track, count: (old?.count ?? 0) + 1, last: date), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    func forget(_ track: Track) {
        entries.removeAll { $0.track.id == track.id }
        save()
    }

    func clear() {
        entries = []
        plays = []
        savePlays()
        skips = [:]
        UserDefaults.standard.removeObject(forKey: "skippedArtists")
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// The rows at the top of Home that follow what the person listens to.
struct PersonalShelves: View {
    let known: [Track]
    @ObservedObject private var history = PlayHistory.shared
    @State private var more: (artist: String, tracks: [Track])?

    var body: some View {
        if !history.entries.isEmpty {
            SongShelf(title: "Recently Played", tracks: history.recent)
                .contextMenu { Button("Clear Play History", role: .destructive) { history.clear() } }
            if history.mostPlayed.count > 1 { SongShelf(title: "Most Played", tracks: history.mostPlayed) }
            // "More from <artist>" is hidden for now.
        }
    }

    /// Songs by a favourite artist that have not been played yet.
    private func findMore() async {
        let played = Set(history.entries.map(\.track.id))
        for artist in history.topArtists.prefix(3) {
            let tracks = await ArtistSongs.find(artist, in: known).filter { !played.contains($0.id) }
            if Task.isCancelled { return }
            if tracks.count > 1 {
                more = (artist, Array(tracks.prefix(20)))
                return
            }
        }
        more = nil
    }
}

/// A title above a row of covers.
struct SongShelf: View {
    let title: String
    let tracks: [Track]
    var open: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                let name = Text(title).font(.system(size: 19, weight: .bold))
                if let open {
                    Button(action: open) {
                        HStack(spacing: 5) {
                            name
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    name
                }
            }
            .padding(.horizontal, 28)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(tracks) { TrackCard(track: $0, tracks: tracks) }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 6)
            }
            .frame(height: 222)
        }
    }
}
