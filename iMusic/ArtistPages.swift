import SwiftUI
import Combine

/// Opens artist and album pages from anywhere in the app.
final class Navigator {
    static let shared = Navigator()

    enum Destination: Hashable {
        case artist(String)
        case album(String, artist: String)
    }

    let opened = PassthroughSubject<Destination, Never>()
    func open(_ destination: Destination) { opened.send(destination) }
}

extension Track {
    var hasArtist: Bool { !displayArtist.isEmpty && displayArtist != "Unknown Artist" }

    /// True for the artist alone, and for "Artist, Someone Else".
    func isBy(_ name: String) -> Bool {
        ([displayArtist] + displayArtist.components(separatedBy: ", "))
            .contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}

extension Array where Element == Track {
    var onePerAlbum: [Track] {
        var seen = Set<String>()
        return filter { seen.insert($0.album.isEmpty ? $0.id : $0.album.lowercased()).inserted }
    }

    /// Pictures for a collection's cover, one per album.
    var covers: [String] { onePerAlbum.compactMap(\.image) }
}

/// Songs for artist and album pages: those already in the app, then Jamendo.
enum ArtistSongs {
    private static var jamendo: [String: [Track]] = [:]

    static func find(_ artist: String, in known: [Track]) async -> [Track] {
        let mine = known.filter { $0.isBy(artist) }
        let more = await fetch("artist_name", artist, order: "popularity_total")
        return (mine + more.filter { $0.isBy(artist) }).uniqued()
    }

    static func album(_ album: String, by artist: String, in known: [Track]) async -> [Track] {
        func matches(_ track: Track) -> Bool {
            track.displayAlbum.caseInsensitiveCompare(album) == .orderedSame && track.isBy(artist)
        }
        let mine = known.filter(matches)
        let more = await fetch("album_name", album, order: "id")
        return (mine + more.filter(matches)).uniqued()
    }

    /// Jamendo's own lookup by exact name. Finding nothing is fine: most artists are not on Jamendo.
    private static func fetch(_ field: String, _ name: String, order: String) async -> [Track] {
        let key = "\(field)=\(name)"
        if let found = jamendo[key] { return found }
        var parts = URLComponents(string: "https://api.jamendo.com/v3.0/tracks/")!
        parts.queryItems = [("client_id", JamendoService.clientID), ("format", "json"), ("limit", "50"),
                            ("order", order), (field, name)].map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = parts.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(JamendoResponse.self, from: data) else { return [] }
        let tracks = response.results.map(\.track)
        jamendo[key] = tracks
        return tracks
    }
}

/// An artist's or album's songs.
struct DestinationPage: View {
    let destination: Navigator.Destination
    let known: [Track]
    let goBack: () -> Void
    @State private var tracks: [Track]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button(action: goBack) {
                    Label("Back", systemImage: "chevron.left").contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.musicAccent)
                .keyboardShortcut("[", modifiers: .command)

                let songs = tracks ?? []
                CollectionHeader(title: title, icon: icon, gradient: Self.gradient, subtitle: subtitle,
                                 tracks: songs, covers: covers)
                if tracks == nil {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else if songs.isEmpty {
                    Text("No songs found.").foregroundStyle(.secondary)
                } else {
                    if case .artist = destination, !albums.isEmpty {
                        Text("Albums").font(.system(size: 19, weight: .bold))
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 18) {
                                ForEach(albums) { AlbumCard(track: $0) }
                            }
                            .padding(.vertical, 4)
                        }
                        Text("Songs").font(.system(size: 19, weight: .bold))
                    }
                    SongList(tracks: songs)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
        }
        .task {
            switch destination {
            case .artist(let name): tracks = await ArtistSongs.find(name, in: known)
            case .album(let album, let artist): tracks = await ArtistSongs.album(album, by: artist, in: known)
            }
        }
    }

    private static let gradient = LinearGradient(colors: [.gray, .black], startPoint: .topLeading, endPoint: .bottomTrailing)

    private var title: String {
        switch destination {
        case .artist(let name): name
        case .album(let album, _): album
        }
    }

    private var icon: String {
        if case .artist = destination { "music.mic" } else { "square.stack" }
    }

    private var covers: [String] {
        let covers = (tracks ?? []).covers
        if case .album = destination { return Array(covers.prefix(1)) }
        return covers
    }

    private var subtitle: String {
        guard let tracks else { return "Finding songs…" }
        let count = tracks.count == 1 ? "1 song" : "\(tracks.count) songs"
        if case .album(_, let artist) = destination { return "\(artist) · \(count)" }
        return count
    }

    /// One song from each album, for its name and cover.
    private var albums: [Track] { (tracks ?? []).filter { !$0.displayAlbum.isEmpty }.onePerAlbum }
}

private struct AlbumCard: View {
    let track: Track

    var body: some View {
        Button { Navigator.shared.open(.album(track.displayAlbum, artist: track.displayArtist)) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(urlString: track.image, cornerRadius: 10)
                Text(track.displayAlbum).font(.system(size: 13)).lineLimit(1)
            }
            .frame(width: 140)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Album \(track.displayAlbum)")
    }
}

/// An artist or album name that opens its page.
struct PageLink: View {
    let text: String
    let destination: Navigator.Destination?
    @State private var hovering = false

    static func artist(_ track: Track) -> PageLink {
        PageLink(text: track.displayArtist, destination: track.hasArtist ? .artist(track.displayArtist) : nil)
    }

    static func album(_ track: Track) -> PageLink {
        let name = track.displayAlbum
        return PageLink(text: name, destination: name.isEmpty || !track.hasArtist ? nil : .album(name, artist: track.displayArtist))
    }

    var body: some View {
        if let destination {
            Button { Navigator.shared.open(destination) } label: {
                Text(text).underline(hovering)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        } else {
            Text(text)
        }
    }
}
