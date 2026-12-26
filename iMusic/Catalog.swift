import SwiftUI
import Combine

/// A genre page. Its songs are well-known picks, each found on Zade.
struct Genre: Identifiable, Hashable {
    let name: String
    let icon: String
    let hue: Double
    /// Well-known songs, as (title, artist), looked up on Zade in this order.
    var picks: [Pick] = []
    /// False for classical music, where Zade lists the performer rather than the composer.
    var matchesArtist = true
    var id: String { name }

    struct Pick: Hashable {
        let title: String
        let artist: String
        init(_ title: String, _ artist: String) { self.title = title; self.artist = artist }
    }

    static func == (a: Genre, b: Genre) -> Bool { a.name == b.name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }

    var gradient: LinearGradient {
        LinearGradient(
            colors: [Color(hue: hue, saturation: 0.62, brightness: 0.95),
                     Color(hue: hue, saturation: 0.85, brightness: 0.62)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    // Checked against Zade: each of these is there under this title and artist.
    static let all: [Genre] = [
        Genre(name: "Pop", icon: "star", hue: 0.94, picks: [
            .init("Blinding Lights", "The Weeknd"), .init("Shape of You", "Ed Sheeran"), .init("Levitating", "Dua Lipa"),
            .init("As It Was", "Harry Styles"), .init("Bad Guy", "Billie Eilish"), .init("Flowers", "Miley Cyrus"),
            .init("Anti-Hero", "Taylor Swift"), .init("Espresso", "Sabrina Carpenter"), .init("Die With A Smile", "Lady Gaga"),
            .init("Uptown Funk", "Mark Ronson"), .init("Despacito", "Luis Fonsi"), .init("Watermelon Sugar", "Harry Styles"),
        ]),
        Genre(name: "Rock", icon: "guitars", hue: 0.01, picks: [
            .init("Bohemian Rhapsody", "Queen"), .init("Hotel California", "Eagles"), .init("Sweet Child O' Mine", "Guns N' Roses"),
            .init("Come As You Are", "Nirvana"), .init("Back In Black", "AC/DC"), .init("Believer", "Imagine Dragons"),
            .init("Numb", "Linkin Park"), .init("Seven Nation Army", "The White Stripes"), .init("Mr. Brightside", "The Killers"),
            .init("Stairway to Heaven", "Led Zeppelin"), .init("Wonderwall", "Oasis"), .init("Highway to Hell", "AC/DC"),
        ]),
        Genre(name: "Electronic", icon: "waveform", hue: 0.55, picks: [
            .init("Wake Me Up", "Avicii"), .init("Get Lucky", "Daft Punk"), .init("Titanium", "David Guetta"),
            .init("Faded", "Alan Walker"), .init("Animals", "Martin Garrix"), .init("Levels", "Avicii"),
            .init("One More Time", "Daft Punk"), .init("Summer", "Calvin Harris"), .init("Closer", "The Chainsmokers"),
            .init("Don't You Worry Child", "Swedish House Mafia"), .init("Sweet Dreams", "Eurythmics"),
            .init("Scary Monsters and Nice Sprites", "Skrillex"),
        ]),
        Genre(name: "Jazz", icon: "music.quarternote.3", hue: 0.09, picks: [
            .init("Fly Me to the Moon", "Frank Sinatra"), .init("La Vie en rose", "Louis Armstrong"), .init("Take Five", "Dave Brubeck"),
            .init("Feeling Good", "Nina Simone"), .init("So What", "Miles Davis"), .init("Dream a Little Dream of Me", "Ella Fitzgerald"),
            .init("My Way", "Frank Sinatra"), .init("Autumn Leaves", "Nat King Cole"), .init("Sway", "Michael Bublé"),
            .init("Don't Know Why", "Norah Jones"), .init("Cheek to Cheek", "Ella Fitzgerald"), .init("Blue in Green", "Miles Davis"),
        ]),
        Genre(name: "Hip Hop", icon: "beats.headphones", hue: 0.76, picks: [
            .init("Lose Yourself", "Eminem"), .init("HUMBLE.", "Kendrick Lamar"), .init("God's Plan", "Drake"),
            .init("SICKO MODE", "Travis Scott"), .init("In Da Club", "50 Cent"), .init("Still D.R.E.", "Dr. Dre"),
            .init("Mockingbird", "Eminem"), .init("Not Like Us", "Kendrick Lamar"), .init("Stronger", "Kanye West"),
            .init("Rockstar", "Post Malone"), .init("Without Me", "Eminem"), .init("Juicy", "The Notorious B.I.G."),
        ]),
        Genre(name: "Classical", icon: "pianokeys", hue: 0.62, picks: [
            .init("Clair de Lune", "Debussy"), .init("Fur Elise", "Beethoven"), .init("Moonlight Sonata", "Beethoven"),
            .init("Canon in D", "Pachelbel"), .init("Gymnopedie", "Satie"), .init("Spring", "Vivaldi"),
            .init("Swan Lake", "Tchaikovsky"), .init("Nocturne", "Chopin"), .init("Bolero", "Ravel"),
            .init("Hungarian Dance", "Brahms"), .init("Ave Maria", "Schubert"), .init("The Blue Danube", "Strauss"),
        ], matchesArtist: false),
        Genre(name: "Chill", icon: "leaf", hue: 0.42, picks: [
            .init("Sunflower", "Post Malone"), .init("Riptide", "Vance Joy"), .init("Let Her Go", "Passenger"),
            .init("Sweater Weather", "The Neighbourhood"), .init("Heat Waves", "Glass Animals"), .init("Location", "Khalid"),
            .init("Electric Feel", "MGMT"), .init("Coffee", "Beabadoobee"), .init("Ocean Eyes", "Billie Eilish"),
            .init("Apocalypse", "Cigarettes After Sex"), .init("Yellow", "Coldplay"), .init("Here Comes the Sun", "The Beatles"),
        ]),
        Genre(name: "Acoustic", icon: "music.mic", hue: 0.13, picks: [
            .init("Perfect", "Ed Sheeran"), .init("Hallelujah", "Jeff Buckley"), .init("I'm Yours", "Jason Mraz"),
            .init("Banana Pancakes", "Jack Johnson"), .init("The Night We Met", "Lord Huron"), .init("Photograph", "Ed Sheeran"),
            .init("Let It Be", "The Beatles"), .init("Stand By Me", "Ben E. King"), .init("Wish You Were Here", "Pink Floyd"),
            .init("Blackbird", "The Beatles"), .init("Somewhere Only We Know", "Keane"),
        ]),
    ]
}

/// Loads each genre once and keeps it while the app is open.
/// Each well-known pick is looked up on Zade; if none are found (no internet, say),
/// a plain Zade search for the genre's name is tried, then Jamendo.
final class CatalogStore: ObservableObject {
    enum Shelf {
        case loading
        case loaded([Track])
        case failed(String)
    }

    @Published private(set) var shelves: [String: Shelf] = [:]
    private var reconnected: AnyCancellable?

    init() {
        // Back online: each row that failed loads again on its own.
        reconnected = Connectivity.shared.$reconnects.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.retryFailed() }
        }
    }

    func retryFailed() {
        for genre in Genre.all {
            if case .failed = shelves[genre.id] { load(genre, retry: true) }
        }
    }

    func load(_ genre: Genre, retry: Bool = false) {
        if shelves[genre.id] != nil, !retry { return }
        shelves[genre.id] = .loading
        Task {
            let picked = await Self.findPicks(of: genre)
            if !picked.isEmpty {
                shelves[genre.id] = .loaded(picked)
                return
            }
            if let tracks = try? await ZadeService.search(query: genre.name), !tracks.isEmpty {
                shelves[genre.id] = .loaded(tracks)
                return
            }
            do {
                shelves[genre.id] = .loaded(try await JamendoService.search(query: genre.name))
            } catch {
                shelves[genre.id] = .failed(error.localizedDescription)
            }
        }
    }

    /// Looks up all picks at once and keeps the list's order, skipping any Zade doesn't have.
    private static func findPicks(of genre: Genre) async -> [Track] {
        await withTaskGroup(of: (Int, Track?).self) { group in
            for (index, pick) in genre.picks.enumerated() {
                group.addTask {
                    let results = (try? await ZadeService.search(query: "\(pick.title) \(pick.artist)", limit: 10)) ?? []
                    return (index, results.first { matches($0, pick, artist: genre.matchesArtist) })
                }
            }
            var found: [Int: Track] = [:]
            for await (index, track) in group { found[index] = track }
            return (0..<genre.picks.count).compactMap { found[$0] }.uniqued()
        }
    }

    /// Same song: the title starts the same way, by the same artist when that matters,
    /// and not an unofficial remix or karaoke version.
    nonisolated private static func matches(_ track: Track, _ pick: Genre.Pick, artist: Bool) -> Bool {
        let title = track.displayName.lowercased()
        let wanted = pick.title.lowercased()
        guard title.hasPrefix(String(wanted.prefix(10))) else { return false }
        if artist && !track.displayArtist.lowercased().contains(pick.artist.lowercased()) { return false }
        let extras = ["remix", "karaoke", "cover", "instrumental", "slowed", "sped up", "8d"]
        return !extras.contains { title.contains($0) && !wanted.contains($0) }
    }
}
