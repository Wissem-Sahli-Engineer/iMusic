import SwiftUI
import AVFoundation
import Combine
import CryptoKit
import UniformTypeIdentifiers

/// Music files the person added from their Mac. The app keeps its own copy, so
/// they play offline and keep working if the original is moved. On the same disk
/// the copy shares storage with the original; see MusicSpace.
final class MyMusic: ObservableObject {
    static let shared = MyMusic()

    nonisolated struct Song: Codable, Sendable {
        let track: Track
        let number: Int?
    }

    @Published private(set) var songs: [Song] = []
    /// Shown while files are being added.
    @Published private(set) var progress: String?
    /// What happened the last time files were added.
    @Published var summary: String?

    var tracks: [Track] { songs.map(\.track) }

    private init() {
        songs = (try? JSONDecoder().decode([Song].self, from: Data(contentsOf: Self.index))) ?? []
    }

    // MARK: Files

    private nonisolated static let folder = URL.applicationSupportDirectory.appending(path: "My Music", directoryHint: .isDirectory)
    private nonisolated static var index: URL { folder.appending(path: "library.json") }

    static func file(for track: Track) -> URL? {
        track.source == .file ? folder.appending(path: track.audio) : nil
    }

    // MARK: Adding and removing

    /// Adds audio files, and everything inside folders.
    func add(_ urls: [URL]) {
        guard progress == nil, !urls.isEmpty else { return }
        summary = nil
        progress = "Adding music…"
        Task {
            // Files picked in a window may only be read between these two calls.
            let opened = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }

            let files = await Task.detached { Self.audioFiles(in: urls) }.value
            var added = 0, already = 0, failed: [String] = []
            for (index, file) in files.enumerated() {
                progress = "Adding \(index + 1) of \(files.count)…"
                do {
                    let song = try await Self.read(file)
                    if songs.contains(where: { $0.track.id == song.track.id }) {
                        already += 1
                    } else {
                        songs.append(song)
                        added += 1
                    }
                } catch {
                    failed.append(file.lastPathComponent)
                }
            }
            if added > 0 { sortAndSave() }
            progress = nil
            summary = Self.describe(added: added, already: already, failed: failed)
        }
    }

    /// Removes the app's copy (to the Trash). The original file is not touched.
    func remove(_ track: Track) {
        guard let file = Self.file(for: track) else { return }
        try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
        songs.removeAll { $0.track.id == track.id }
        sortAndSave()
        for playlist in PlaylistStore.shared.playlists { PlaylistStore.shared.remove(track, from: playlist.id) }
        if LikedSongs.shared.contains(track) { LikedSongs.shared.toggle(track) }
        PlayerManager.shared.removeFromQueue(track)
        PlayHistory.shared.forget(track)
    }

    func search(_ text: String) -> [Track] {
        let words = text.split(separator: " ")
        return tracks.filter { track in
            let all = "\(track.title) \(track.artist) \(track.album)"
            return !words.isEmpty && words.allSatisfy { all.localizedStandardContains($0) }
        }
    }

    /// By artist, then album, then the order on the album.
    private func sortAndSave() {
        songs.sort { a, b in
            for (x, y) in [(a.track.artist, b.track.artist), (a.track.album, b.track.album)] {
                let order = x.localizedStandardCompare(y)
                if order != .orderedSame { return order == .orderedAscending }
            }
            if let x = a.number, let y = b.number, x != y { return x < y }
            return a.track.title.localizedStandardCompare(b.track.title) == .orderedAscending
        }
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(songs).write(to: Self.index, options: .atomic)
        } catch {
            summary = "Couldn’t save My Music: \(error.localizedDescription)"
        }
    }

    private static func describe(added: Int, already: Int, failed: [String]) -> String {
        var parts: [String] = []
        if added > 0 { parts.append(added == 1 ? "Added 1 song." : "Added \(added) songs.") }
        if already > 0 { parts.append(already == 1 ? "1 was already here." : "\(already) were already here.") }
        if !failed.isEmpty {
            let names = failed.prefix(3).joined(separator: ", ") + (failed.count > 3 ? " and \(failed.count - 3) more" : "")
            parts.append("Couldn’t add \(names). The file may be protected or in a format macOS can’t play.")
        }
        return parts.isEmpty ? "No music files found." : parts.joined(separator: " ")
    }

    // MARK: Reading files

    private nonisolated static func audioFiles(in urls: [URL]) -> [URL] {
        func isAudio(_ url: URL) -> Bool {
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true
        }
        return urls.flatMap { url -> [URL] in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                return [url] // named by the person, so say so if it can't be added
            }
            let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
            return (inside?.compactMap { $0 as? URL } ?? []).filter(isAudio)
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
    }

    @concurrent
    private nonisolated static func read(_ file: URL) async throws -> Song {
        // The same file always gets the same id, so it can't be added twice.
        let id = try fingerprint(file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: "\(id).\(file.pathExtension.lowercased())")
        let isNew = !FileManager.default.fileExists(atPath: copy.path)
        if isNew { try FileManager.default.copyItem(at: file, to: copy) }
        do {
            // Read from the copy: macOS can't always open a dropped file's contents in place.
            return try await describe(copy, id: id, name: file.deletingPathExtension().lastPathComponent)
        } catch {
            if isNew { try? FileManager.default.removeItem(at: copy) }
            throw error
        }
    }

    @concurrent
    private nonisolated static func describe(_ copy: URL, id: String, name: String) async throws -> Song {
        let asset = AVURLAsset(url: copy)
        let (playable, protected, length, common, all) = try await asset.load(
            .isPlayable, .hasProtectedContent, .duration, .commonMetadata, .metadata)
        guard playable, !protected, try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: id).first,
                  let value = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return nil }
            return value.isEmpty ? nil : value
        }

        var image: String?
        if let item = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await item.load(.dataValue) {
            let name = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
            let cover = folder.appending(path: "cover-\(name)")
            if !FileManager.default.fileExists(atPath: cover.path) { try? data.write(to: cover) }
            image = cover.absoluteString
        }

        let split = name.components(separatedBy: " - ")
        let title = await text(.commonIdentifierTitle)
        let artist = await text(.commonIdentifierArtist)
        let album = await text(.commonIdentifierAlbumName)
        // Files without tags are often named "Artist - Song".
        let named = title == nil && artist == nil && split.count == 2

        let track = Track(id: "file-" + id, title: title ?? (named ? split[1] : name),
                          artist: artist ?? (named ? split[0] : "Unknown Artist"), album: album ?? "",
                          image: image, audio: copy.lastPathComponent,
                          duration: length.seconds.isFinite ? Int(length.seconds.rounded()) : nil, source: .file)
        return Song(track: track, number: await trackNumber(all))
    }

    private nonisolated static func trackNumber(_ items: [AVMetadataItem]) async -> Int? {
        if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .id3MetadataTrackNumber).first,
           let text = try? await item.load(.stringValue) {
            return Int(text.prefix { $0.isNumber }) // "3/12"
        }
        if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .iTunesMetadataTrackNumber).first,
           let data = try? await item.load(.dataValue), data.count >= 4 {
            let bytes = [UInt8](data)
            return Int(bytes[2]) << 8 | Int(bytes[3])
        }
        return nil
    }

    private nonisolated static func fingerprint(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// The person's own files. More can be dropped anywhere on the page.
struct MyMusicPage: View {
    @ObservedObject private var music = MyMusic.shared
    @State private var isChoosing = false
    @State private var isTargeted = false

    var body: some View {
        let tracks = music.tracks
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                CollectionHeader(
                    title: "My Music", icon: "music.note",
                    gradient: LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing),
                    subtitle: tracks.count == 1 ? "1 song" : "\(tracks.count) songs", tracks: tracks)
                HStack(spacing: 12) {
                    Button("Add Music…", systemImage: "plus") { isChoosing = true }
                        .disabled(music.progress != nil)
                    if let progress = music.progress {
                        ProgressView().controlSize(.small)
                        Text(progress).foregroundStyle(.secondary)
                    } else if let summary = music.summary {
                        Text(summary).foregroundStyle(.secondary)
                    }
                }
                if tracks.isEmpty {
                    ContentUnavailableView("No Music Yet", systemImage: "music.note",
                                           description: Text("Drag MP3s, other music files or whole folders here from Finder."))
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    SongList(tracks: tracks)
                }
            }
            .padding(28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.musicAccent, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            music.add(files)
            return !files.isEmpty
        } isTargeted: { isTargeted = $0 }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { music.add(urls) }
        }
    }
}
