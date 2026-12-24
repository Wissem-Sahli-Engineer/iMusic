import SwiftUI
import Combine
import CoreTransferable
import UniformTypeIdentifiers

/// Lets a song be dragged onto a playlist, or to a new place in a list.
nonisolated extension Track: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

struct Playlist: Identifiable, Codable {
    var id = UUID()
    var name: String
    var tracks: [Track] = []

    var gradient: LinearGradient {
        // A colour that stays the same for this playlist.
        let hue = Double(id.uuid.0) / 255
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.9),
                                       Color(hue: hue, saturation: 0.8, brightness: 0.45)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private enum CodingKeys: CodingKey { case id, name, tracks }

    init(name: String, tracks: [Track] = []) {
        self.name = name
        self.tracks = tracks
    }

    /// Skips a song that can't be read instead of losing the whole playlist.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        tracks = try values.decode([Readable].self, forKey: .tracks).compactMap(\.track)
    }

    private struct Readable: Decodable {
        let track: Track?
        init(from decoder: Decoder) throws { track = try? Track(from: decoder) }
    }
}

/// The person's playlists, saved between launches. Each song is in a playlist once.
final class PlaylistStore: ObservableObject {
    static let shared = PlaylistStore()
    private static let key = "playlists"

    /// A name being typed in: for a new playlist, or an existing one.
    enum Naming {
        case new([Track])
        case rename(Playlist.ID)
    }

    @Published private(set) var playlists: [Playlist] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(playlists) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }
    @Published var naming: Naming?
    @Published var nameField = ""
    @Published var deleting: Playlist?

    private init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key) else { return }
        if let saved = try? JSONDecoder().decode([Playlist].self, from: data) {
            playlists = saved
        } else {
            // Never overwrite playlists that could not be read.
            UserDefaults.standard.set(data, forKey: Self.key + "-unreadable")
        }
    }

    subscript(id: Playlist.ID) -> Playlist? { playlists.first { $0.id == id } }

    // MARK: Creating, renaming, deleting

    func startNew(with tracks: [Track] = []) {
        nameField = ""
        naming = .new(tracks)
    }

    func startRename(_ playlist: Playlist) {
        nameField = playlist.name
        naming = .rename(playlist.id)
    }

    /// Returns the new playlist, if one was made.
    @discardableResult
    func finishNaming() -> Playlist? {
        defer { naming = nil }
        let name = nameField.trimmingCharacters(in: .whitespacesAndNewlines)
        switch naming {
        case .new(let tracks):
            let playlist = Playlist(name: name.isEmpty ? "New Playlist" : name, tracks: tracks)
            playlists.append(playlist)
            return playlist
        case .rename(let id):
            if !name.isEmpty { change(id) { $0.name = name } }
        case nil: break
        }
        return nil
    }

    func delete(_ playlist: Playlist) { playlists.removeAll { $0.id == playlist.id } }

    // MARK: Songs

    func add(_ track: Track, to id: Playlist.ID) {
        change(id) { playlist in
            if !playlist.tracks.contains(where: { $0.id == track.id }) { playlist.tracks.append(track) }
        }
    }

    func remove(_ track: Track, from id: Playlist.ID) {
        change(id) { $0.tracks.removeAll { $0.id == track.id } }
    }

    /// Puts a song before another one, or last. Adds it if it is not in the playlist yet.
    func place(_ track: Track, before target: Track?, in id: Playlist.ID) {
        change(id) { $0.tracks.place(track, before: target) }
    }

    private func change(_ id: Playlist.ID, _ edit: (inout Playlist) -> Void) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        edit(&playlists[index])
    }
}

extension Array where Element == Track {
    mutating func place(_ track: Track, before target: Track?) {
        if track.id == target?.id { return }
        removeAll { $0.id == track.id }
        insert(track, at: target.flatMap { t in firstIndex { $0.id == t.id } } ?? endIndex)
    }
}

// MARK: Views

/// Takes a dropped song, showing a line where it will land.
struct SongDrop: ViewModifier {
    let action: (Track) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if isTargeted { Capsule().fill(Color.musicAccent).frame(height: 3).offset(y: -1.5) }
            }
            .dropDestination(for: Track.self) { tracks, _ in
                tracks.forEach(action)
                return !tracks.isEmpty
            } isTargeted: { isTargeted = $0 }
    }
}

/// A playlist in the sidebar. Songs can be dropped on it.
struct PlaylistLabel: View {
    let playlist: Playlist
    @State private var isTargeted = false

    var body: some View {
        Label(playlist.name, systemImage: "music.note.list")
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 6).fill(Color.musicAccent.opacity(0.35)).padding(-4)
                }
            }
            .dropDestination(for: Track.self) { tracks, _ in
                tracks.forEach { PlaylistStore.shared.add($0, to: playlist.id) }
                return !tracks.isEmpty
            } isTargeted: { isTargeted = $0 }
            .contextMenu {
                Button("Rename…") { PlaylistStore.shared.startRename(playlist) }
                Button("Delete…", role: .destructive) { PlaylistStore.shared.deleting = playlist }
            }
    }
}

/// What every song offers when right-clicked.
struct TrackMenu: View {
    let track: Track
    @ObservedObject private var store = PlaylistStore.shared
    @ObservedObject private var liked = LikedSongs.shared

    var body: some View {
        Button("Play Next") { PlayerManager.shared.playNext(track) }
        Button("Play Last") { PlayerManager.shared.playLast(track) }
        if track.hasArtist {
            Divider()
            Button("Go to Artist") { Navigator.shared.open(.artist(track.displayArtist)) }
            if !track.displayAlbum.isEmpty {
                Button("Go to Album") { Navigator.shared.open(.album(track.displayAlbum, artist: track.displayArtist)) }
            }
        }
        Divider()
        Menu("Add to Playlist") {
            Button("New Playlist…") { store.startNew(with: [track]) }
            if !store.playlists.isEmpty { Divider() }
            ForEach(store.playlists) { playlist in
                Button(playlist.name) { store.add(track, to: playlist.id) }
                    .disabled(playlist.tracks.contains { $0.id == track.id })
            }
        }
        Button(liked.contains(track) ? "Remove from Liked Songs" : "Add to Liked Songs") { liked.toggle(track) }
    }
}

struct PlaylistPage: View {
    let id: Playlist.ID
    @ObservedObject private var store = PlaylistStore.shared

    var body: some View {
        if let playlist = store[id] {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    CollectionHeader(
                        title: playlist.name, icon: "music.note.list", gradient: playlist.gradient,
                        subtitle: summary(playlist.tracks), tracks: playlist.tracks,
                        covers: playlist.tracks.covers
                    )
                    if playlist.tracks.isEmpty {
                        ContentUnavailableView("No Songs Yet", systemImage: "music.note.list",
                                               description: Text("Drag songs onto this playlist in the sidebar, or right-click a song and choose Add to Playlist."))
                            .frame(maxWidth: .infinity, minHeight: 220)
                    } else {
                        SongList(tracks: playlist.tracks, playlistID: id)
                    }
                }
                .padding(28)
            }
        } else {
            ContentUnavailableView("Playlist Deleted", systemImage: "music.note.list")
        }
    }

    private func summary(_ tracks: [Track]) -> String {
        let count = tracks.count == 1 ? "1 song" : "\(tracks.count) songs"
        let minutes = tracks.compactMap(\.duration).reduce(0, +) / 60
        return minutes > 0 ? "\(count), \(minutes) min" : count
    }
}

/// One cover, or four in a square, taken from the songs in a playlist.
struct MosaicCover: View {
    let covers: [String]

    var body: some View {
        Group {
            if covers.count >= 4 {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { tile(0); tile(1) }
                    GridRow { tile(2); tile(3) }
                }
            } else {
                tile(0)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func tile(_ index: Int) -> some View { Artwork(urlString: covers[index], cornerRadius: 0) }

    /// Different covers only, so an album does not fill the square with one picture.
    init(covers: [String]) {
        var seen = Set<String>()
        self.covers = covers.filter { seen.insert($0).inserted }
    }
}
