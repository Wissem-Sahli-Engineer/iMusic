import SwiftUI
import AppKit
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
    static let defaultIcon = "music.note.list"

    var id = UUID()
    var name: String
    var tracks: [Track] = []
    /// The symbol in the sidebar, and on the cover when there is no photo.
    var icon = Playlist.defaultIcon
    /// A photo the person chose, saved in PlaylistStore.coversFolder.
    var coverFile: String?
    /// What the big cover on the playlist's page shows.
    var cover = CoverChoice.songs

    enum CoverChoice: Codable, Hashable {
        /// Up to four song covers, picked automatically.
        case songs
        /// The cover of one song, by track ID.
        case song(String)
        /// The playlist's icon on a colour blend.
        case icon
        /// The photo in coverFile.
        case photo
    }

    var coverURL: URL? { coverFile.map { PlaylistStore.coversFolder.appending(path: $0) } }

    /// The photo to show, if the cover is a photo.
    var coverPhoto: URL? { cover == .photo ? coverURL : nil }

    /// Song pictures for the cover; empty means the icon is drawn instead.
    var coverImages: [String] {
        switch cover {
        case .songs: tracks.covers
        case .song(let id): tracks.first { $0.id == id }?.image.map { [$0] } ?? tracks.covers
        case .icon, .photo: []
        }
    }

    var gradient: LinearGradient {
        // A colour that stays the same for this playlist.
        let hue = Double(id.uuid.0) / 255
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.9),
                                       Color(hue: hue, saturation: 0.8, brightness: 0.45)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private enum CodingKeys: CodingKey { case id, name, tracks, icon, coverFile, cover }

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
        // Playlists saved before these existed have neither.
        icon = try values.decodeIfPresent(String.self, forKey: .icon) ?? Playlist.defaultIcon
        coverFile = try values.decodeIfPresent(String.self, forKey: .coverFile)
        cover = try values.decodeIfPresent(CoverChoice.self, forKey: .cover) ?? (coverFile == nil ? .songs : .photo)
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

    func delete(_ playlist: Playlist) {
        if let cover = playlist.coverURL { try? FileManager.default.removeItem(at: cover) }
        playlists.removeAll { $0.id == playlist.id }
    }

    // MARK: Look

    /// The playlist being customized, shown in a sheet.
    @Published var customizing: Playlist.ID?

    /// ~/Library/Application Support/iMusic/Playlist Covers
    nonisolated static let coversFolder = URL.applicationSupportDirectory
        .appending(path: "iMusic/Playlist Covers", directoryHint: .isDirectory)

    func setCover(_ choice: Playlist.CoverChoice, for id: Playlist.ID) {
        change(id) { $0.cover = choice }
    }

    func setIcon(_ icon: String, for id: Playlist.ID) {
        change(id) { $0.icon = icon }
    }

    /// Saves a copy of the photo, scaled down, as the playlist's cover.
    func setCover(from file: URL, for id: Playlist.ID) throws {
        let opened = file.startAccessingSecurityScopedResource()
        defer { if opened { file.stopAccessingSecurityScopedResource() } }
        guard let image = NSImage(contentsOf: file) else { throw CocoaError(.fileReadCorruptFile) }
        let data = try Self.squareJPEG(image, side: 800)
        try FileManager.default.createDirectory(at: Self.coversFolder, withIntermediateDirectories: true)
        // A new name each time, so the new picture shows instead of a cached old one.
        let name = "\(id.uuidString)-\(Int(Date().timeIntervalSince1970)).jpg"
        try data.write(to: Self.coversFolder.appending(path: name))
        let old = self[id]?.coverURL
        change(id) { $0.coverFile = name; $0.cover = .photo }
        if let old { try? FileManager.default.removeItem(at: old) }
    }

    func removeCover(for id: Playlist.ID) {
        if let old = self[id]?.coverURL { try? FileManager.default.removeItem(at: old) }
        change(id) {
            $0.coverFile = nil
            if $0.cover == .photo { $0.cover = .songs }
        }
    }

    /// Crops the middle square and saves it as a JPEG.
    private static func squareJPEG(_ image: NSImage, side: CGFloat) throws -> Data {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let crop = CGFloat(min(source.width, source.height))
        let rect = CGRect(x: (CGFloat(source.width) - crop) / 2, y: (CGFloat(source.height) - crop) / 2,
                          width: crop, height: crop)
        let size = Int(min(side, crop))
        guard let square = source.cropping(to: rect),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let scaled = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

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
        Label(playlist.name, systemImage: playlist.icon)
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
                Button("Customize Icon & Photo…") { PlaylistStore.shared.customizing = playlist.id }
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
        Button("Start Radio") { PlayerManager.shared.startRadio(from: track) }
        Button("Share Song…") { ShareCenter.shared.share(track) }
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
                        title: playlist.name, icon: playlist.icon, gradient: playlist.gradient,
                        subtitle: summary(playlist.tracks), tracks: playlist.tracks,
                        covers: playlist.coverImages,
                        photo: playlist.coverPhoto,
                        onEdit: { store.customizing = id },
                        canDownloadAll: true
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

/// Choose a playlist's cover (song covers, one song, its icon or a photo) and its sidebar icon.
struct PlaylistCustomizer: View {
    let id: Playlist.ID
    @ObservedObject private var store = PlaylistStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var isChoosingPhoto = false
    @State private var error: String?

    static let icons = [
        "music.note.list", "music.note", "music.mic", "guitars", "pianokeys", "headphones",
        "beats.headphones", "hifispeaker", "radio", "waveform", "star.fill", "heart.fill",
        "flame.fill", "bolt.fill", "sparkles", "moon.stars.fill", "sun.max.fill", "leaf.fill",
        "cloud.rain.fill", "snowflake", "car.fill", "airplane", "figure.run", "dumbbell.fill",
        "party.popper.fill", "gift.fill", "cup.and.saucer.fill", "book.fill", "gamecontroller.fill", "house.fill",
    ]

    /// The four kinds of cover, for the picker.
    private enum Kind: String, CaseIterable, Identifiable {
        case songs = "Song Covers", song = "One Song", icon = "Icon", photo = "Photo"
        var id: Self { self }
    }

    private func kind(of playlist: Playlist) -> Kind {
        switch playlist.cover {
        case .songs: .songs
        case .song: .song
        case .icon: .icon
        case .photo: .photo
        }
    }

    /// Songs that have artwork to use.
    private func pictured(_ playlist: Playlist) -> [Track] {
        var seen = Set<String>()
        return playlist.tracks.filter { $0.image.map { seen.insert($0).inserted } ?? false }
    }

    var body: some View {
        if let playlist = store[id] {
            VStack(alignment: .leading, spacing: 18) {
                Text("Customize “\(playlist.name)”").font(.system(size: 17, weight: .bold))

                HStack(alignment: .top, spacing: 18) {
                    preview(playlist)
                        .frame(width: 120, height: 120)
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Cover").font(.system(size: 13, weight: .semibold))
                        Picker("Cover", selection: Binding(get: { kind(of: playlist) }, set: { choose($0, playlist) })) {
                            ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        coverOptions(playlist)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Sidebar Icon").font(.system(size: 13, weight: .semibold))
                    Text(playlist.cover == .icon
                         ? "Shown next to the name in the sidebar, and on the cover."
                         : "Shown next to the name in the sidebar.")
                        .font(.callout).foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 8), count: 10), spacing: 8) {
                        ForEach(Self.icons, id: \.self) { icon in
                            iconButton(icon, isSelected: playlist.icon == icon)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 490)
            .fileImporter(isPresented: $isChoosingPhoto, allowedContentTypes: [.image]) { result in
                do {
                    try store.setCover(from: result.get(), for: id)
                    error = nil
                } catch {
                    self.error = "That picture couldn't be used. Try a JPEG or PNG."
                }
            }
        }
    }

    private func choose(_ kind: Kind, _ playlist: Playlist) {
        switch kind {
        case .songs: store.setCover(.songs, for: id)
        case .icon: store.setCover(.icon, for: id)
        case .song:
            if let first = pictured(playlist).first { store.setCover(.song(first.id), for: id) }
        case .photo:
            if playlist.coverFile == nil { isChoosingPhoto = true } else { store.setCover(.photo, for: id) }
        }
    }

    /// What goes under the picker for each kind of cover.
    @ViewBuilder private func coverOptions(_ playlist: Playlist) -> some View {
        switch playlist.cover {
        case .songs:
            hint(playlist.tracks.isEmpty
                 ? "Shows the covers of the songs you add, four at a time."
                 : "Shows the covers of the songs in this playlist, picked automatically.")
        case .song(let chosen):
            hint("Pick the song whose cover you want:")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pictured(playlist)) { track in
                        Button { store.setCover(.song(track.id), for: id) } label: {
                            Artwork(urlString: track.image, cornerRadius: 6)
                                .frame(width: 52, height: 52)
                                .overlay {
                                    if track.id == chosen {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.musicAccent, lineWidth: 3)
                                            .padding(-3)
                                    }
                                }
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .help("\(track.displayName) – \(track.displayArtist)")
                        .accessibilityLabel("\(track.displayName) by \(track.displayArtist)")
                        .accessibilityAddTraits(track.id == chosen ? .isSelected : [])
                    }
                }
            }
        case .icon:
            hint("Shows the sidebar icon below on a colour blend.")
        case .photo:
            hint("Use any picture as the cover. It's cropped to a square.")
            HStack {
                Button("Choose Photo…") { isChoosingPhoto = true }
                if playlist.coverFile != nil {
                    Button("Remove Photo", role: .destructive) { store.removeCover(for: id) }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func preview(_ playlist: Playlist) -> some View {
        if let url = playlist.coverPhoto, let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if !playlist.coverImages.isEmpty {
            MosaicCover(covers: playlist.coverImages)
        } else {
            CollectionCover(title: playlist.name, icon: playlist.icon, fallback: playlist.gradient)
        }
    }

    private func iconButton(_ icon: String, isSelected: Bool) -> some View {
        Button { store.setIcon(icon, for: id) } label: {
            Image(systemName: icon)
                .font(.system(size: 16))
                .frame(width: 38, height: 38)
                .foregroundStyle(isSelected ? .white : .primary)
                .background(isSelected ? AnyShapeStyle(Color.musicAccent) : AnyShapeStyle(.primary.opacity(0.07)),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
