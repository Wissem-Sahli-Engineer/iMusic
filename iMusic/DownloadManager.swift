import Foundation
import AppKit
import SwiftUI
import Combine

/// Downloads songs into ~/Downloads/iMusic and remembers them between launches,
/// so they show on the Downloads page and play from the file, even offline.
/// Works for Zade and Jamendo, which give a direct audio file link.
/// YouTube songs can't be downloaded.
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    private static let key = "downloadedSongs"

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
        guard Self.canDownload(track), state(of: track) == nil || isFailed(track),
              let url = URL(string: track.audio) else { return }
        active[track.id] = .downloading
        Task {
            do {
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
