import Foundation
import AppKit
import AVFoundation
import SwiftUI
import Combine

/// Downloads songs into ~/Downloads/iMusic and remembers them between launches,
/// so they show on the Downloads page and play from the file, even offline.
/// Works for Zade and Jamendo, which give a direct audio file link.
/// YouTube songs can't be downloaded.
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    private static let key = "downloadedSongs"

    enum DownloadError: LocalizedError {
        case onlyPreview
        var errorDescription: String? { "Only a 30-second preview of this song is available" }
    }

    enum State: Equatable {
        case downloading
        case finished(URL)
        case failed(String)
    }

    /// Downloaded songs, newest first.
    @Published private(set) var tracks: [Track] = []
    @Published private var fileNames: [String: String] = [:]
    @Published private var active: [String: State] = [:]

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        let saved = (try? JSONDecoder().decode([Saved].self, from: data)) ?? []
        // Forget songs whose file was deleted or moved in Finder.
        for entry in saved {
            guard let track = entry.track,
                  FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent(entry.fileName).path)
            else { continue }
            tracks.append(track)
            fileNames[track.id] = entry.fileName
        }
    }

    // MARK: Asking about a song

    static func canDownload(_ track: Track) -> Bool { track.source != .youtube }

    func state(of track: Track) -> State? {
        if let file = localFile(for: track) { return .finished(file) }
        return active[track.id]
    }

    /// The saved file for a song, if it has been downloaded.
    func localFile(for track: Track) -> URL? {
        fileNames[track.id].map { Self.folder.appendingPathComponent($0) }
    }

    // MARK: Actions

    func download(_ track: Track) {
        guard Self.canDownload(track), state(of: track) == nil || isFailed(track) else { return }
        active[track.id] = .downloading
        Task {
            do {
                // Deezer only has 30-second previews, so download the full song from Zade.
                var link = track.audio
                if track.source == .deezer {
                    guard let full = await DeezerService.fullVersionURL(of: track) else {
                        throw DownloadError.onlyPreview
                    }
                    link = full
                }
                guard let url = URL(string: link) else { throw URLError(.badURL) }
                let (tempFile, response) = try await URLSession.shared.download(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw URLError(.badServerResponse)
                }
                let destination = try Self.freeLocation(
                    name: "\(track.displayArtist) - \(track.displayName)",
                    ext: Self.fileExtension(url: url, response: response))
                try FileManager.default.moveItem(at: tempFile, to: destination)
                // The temporary file is private to the app; make it readable like a normal download.
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)

                // Lyrics are optional: the song is kept even if none are found.
                let lyrics = await LyricsStore.shared.lyricsForDownload(track)
                if let lyrics {
                    try? lyrics.write(to: Self.lyricsFile(for: destination), atomically: true, encoding: .utf8)
                }
                await Self.tagFile(destination, track: track, lyrics: lyrics)

                active[track.id] = nil
                fileNames[track.id] = destination.lastPathComponent
                tracks.insert(track, at: 0)
                save()
            } catch {
                active[track.id] = .failed(error.localizedDescription)
            }
        }
    }

    /// Deletes the file (to the Trash) and removes the song from Downloads.
    func remove(_ track: Track) {
        if let file = localFile(for: track) {
            try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
            try? FileManager.default.trashItem(at: Self.lyricsFile(for: file), resultingItemURL: nil)
        }
        fileNames[track.id] = nil
        tracks.removeAll { $0.id == track.id }
        save()
    }

    /// Selects the downloaded file in Finder.
    func reveal(_ track: Track) {
        if let file = localFile(for: track) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    func openFolder() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.folder)
    }

    // MARK: Lyrics

    /// "Artist - Song.lrc" next to "Artist - Song.m4a". Many music players read these.
    private static func lyricsFile(for audioFile: URL) -> URL {
        audioFile.deletingPathExtension().appendingPathExtension("lrc")
    }

    func savedLyrics(for track: Track) -> String? {
        guard let file = localFile(for: track) else { return nil }
        return try? String(contentsOf: Self.lyricsFile(for: file), encoding: .utf8)
    }

    /// Saves lyrics for a song that was downloaded before lyrics were saved.
    func saveLyrics(_ text: String, for track: Track) {
        guard let file = localFile(for: track) else { return }
        let lyricsFile = Self.lyricsFile(for: file)
        guard !FileManager.default.fileExists(atPath: lyricsFile.path) else { return }
        try? text.write(to: lyricsFile, atomically: true, encoding: .utf8)
        Task { await Self.tagFile(file, track: track, lyrics: text) }
    }

    /// Writes the title, artist, album and lyrics into an .m4a file, so Music,
    /// QuickTime and Finder show them. The audio is copied as is, not re-encoded.
    private static func tagFile(_ file: URL, track: Track, lyrics: String?) async {
        guard file.pathExtension == "m4a",
              let session = AVAssetExportSession(asset: AVURLAsset(url: file),
                                                 presetName: AVAssetExportPresetPassthrough) else { return }
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            return item
        }
        var items = [item(.iTunesMetadataSongName, track.displayName),
                     item(.iTunesMetadataArtist, track.displayArtist)]
        if !track.displayAlbum.isEmpty { items.append(item(.iTunesMetadataAlbum, track.displayAlbum)) }
        if let lyrics { items.append(item(.iTunesMetadataLyrics, LyricsStore.plainText(fromSaved: lyrics))) }
        session.metadata = items

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        do {
            try await session.export(to: temp, as: .m4a)
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        } catch {
            // The untagged file still plays, and the app still has the .lrc lyrics.
            try? FileManager.default.removeItem(at: temp)
        }
    }

    // MARK: Helpers

    private func isFailed(_ track: Track) -> Bool {
        if case .failed = active[track.id] { return true }
        return false
    }

    /// ~/Downloads/iMusic
    static var folder: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        return downloads.appendingPathComponent("iMusic", isDirectory: true)
    }

    /// A free file name in the folder, adding " 2", " 3"… if the name is taken.
    private static func freeLocation(name: String, ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Characters that aren't allowed in file names.
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        var candidate = folder.appendingPathComponent("\(safe).\(ext)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(safe) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    /// Zade sends AAC audio in .mp4 files, which Music and QuickTime open as .m4a.
    /// Jamendo links have no extension, so the file type comes from the server.
    private static func fileExtension(url: URL, response: URLResponse) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4a", "aac": return "m4a"
        case "mp3": return "mp3"
        default: break
        }
        switch response.mimeType {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/ogg": return "ogg"
        case "audio/flac": return "flac"
        default: return "m4a"
        }
    }

    private func save() {
        let saved = tracks.compactMap { track in fileNames[track.id].map { Saved(track, fileName: $0) } }
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    /// The form a downloaded song is stored in.
    private struct Saved: Codable {
        let id, title, artist, album, audio, source, fileName: String
        let image: String?
        let duration: Int?

        init(_ track: Track, fileName: String) {
            id = track.id; title = track.title; artist = track.artist; album = track.album
            audio = track.audio; source = track.source.rawValue
            image = track.image; duration = track.duration
            self.fileName = fileName
        }

        var track: Track? {
            TrackSource(rawValue: source).map {
                Track(id: id, title: title, artist: artist, album: album, image: image,
                      audio: audio, duration: duration, source: $0)
            }
        }
    }
}

/// Songs saved to ~/Downloads/iMusic. They play from the file, so they work offline.
struct DownloadsPage: View {
    @ObservedObject private var downloads = DownloadManager.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                CollectionHeader(
                    title: "Downloads", icon: "arrow.down.circle.fill",
                    gradient: LinearGradient(colors: [.teal, .blue],
                                             startPoint: .topLeading, endPoint: .bottomTrailing),
                    subtitle: downloads.tracks.count == 1 ? "1 song" : "\(downloads.tracks.count) songs",
                    tracks: downloads.tracks
                )
                Button("Open Downloads Folder", systemImage: "folder") { downloads.openFolder() }
                if downloads.tracks.isEmpty {
                    ContentUnavailableView("No Downloads Yet", systemImage: "arrow.down.circle",
                                           description: Text("Click the download arrow next to a song to save it here."))
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    SongList(tracks: downloads.tracks)
                }
            }
            .padding(28)
        }
    }
}
