import Foundation
import AppKit
import AVFoundation
import SwiftUI
import Combine

/// Downloads songs into the app's folder (Application Support/iMusic/Downloads) and remembers them between launches,
/// so they show on the Downloads page and play from the file, even offline.
/// Works for Zade and Jamendo, which give a direct audio file link.
/// YouTube songs can't be downloaded.
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    private static let key = "downloadedSongs"

    enum DownloadError: LocalizedError {
        case onlyPreview
        var errorDescription: String? { "Only a 30-second preview of this song was found (not on Zade or YouTube)" }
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
        Self.moveFromOldFolder()
        let data = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        let saved = (try? JSONDecoder().decode([Saved].self, from: data)) ?? []
        // Forget songs whose file was deleted or moved in Finder.
        for entry in saved {
            guard let track = entry.track,
                  FileManager.default.fileExists(atPath: Self.location(of: entry.fileName).path)
            else { continue }
            tracks.append(track)
            fileNames[track.id] = entry.fileName
        }
        moveIntoFolder()
    }

    /// YouTube downloads used to be saved in ~/Music/MusicApp. Moves them into
    /// the downloads folder, so all downloads are in one place.
    private func moveIntoFolder() {
        var moved = false
        for (id, name) in fileNames where name.hasPrefix("/") {
            let old = URL(fileURLWithPath: name)
            guard let new = try? Self.freeLocation(name: old.deletingPathExtension().lastPathComponent,
                                                   ext: old.pathExtension),
                  (try? FileManager.default.moveItem(at: old, to: new)) != nil else { continue }
            let oldLyrics = Self.lyricsFile(for: old)
            if FileManager.default.fileExists(atPath: oldLyrics.path) {
                try? FileManager.default.moveItem(at: oldLyrics, to: Self.lyricsFile(for: new))
            }
            fileNames[id] = new.lastPathComponent
            moved = true
        }
        if moved { save() }
    }

    // MARK: Asking about a song

    /// YouTube songs only through the YouTube page (yt-dlp); once saved they count as downloaded.
    static func canDownload(_ track: Track) -> Bool {
        track.source != .youtube || shared.localFile(for: track) != nil
    }

    func state(of track: Track) -> State? {
        if let file = localFile(for: track) { return .finished(file) }
        return active[track.id]
    }

    /// The saved file for a song, if it has been downloaded.
    func localFile(for track: Track) -> URL? {
        fileNames[track.id].map(Self.location(of:))
    }

    // MARK: Actions

    func download(_ track: Track) {
        guard canStart(track) else { return }
        queued.removeAll { $0.id == track.id }
        active[track.id] = .downloading
        Task { await perform(track) }
    }

    // MARK: Downloading many songs

    /// Songs waiting their turn, from "Download All". Two download at a time.
    @Published private(set) var queued: [Track] = []
    private var running = 0

    private func canStart(_ track: Track) -> Bool {
        track.source != .file && Self.canDownload(track) && (state(of: track) == nil || isFailed(track))
    }

    func isQueued(_ track: Track) -> Bool { queued.contains { $0.id == track.id } }

    /// Downloads every song in the list that isn't saved yet, two at a time.
    func downloadAll(_ tracks: [Track]) {
        for track in tracks where canStart(track) && !isQueued(track) { queued.append(track) }
        startQueued()
    }

    /// Stops songs from this list that haven't started yet. Ones already downloading finish.
    func cancelQueued(_ tracks: [Track]) {
        let ids = Set(tracks.map(\.id))
        queued.removeAll { ids.contains($0.id) }
    }

    private func startQueued() {
        while running < 2, !queued.isEmpty {
            let track = queued.removeFirst()
            guard canStart(track) else { continue }
            active[track.id] = .downloading
            running += 1
            Task {
                await perform(track)
                running -= 1
                startQueued()
            }
        }
    }

    private func perform(_ track: Track) async {
            do {
                // Deezer only has 30-second previews, so download the full song from Zade,
                // or from YouTube when Zade doesn't have it.
                var link = track.audio
                if track.source == .deezer {
                    guard let full = await DeezerService.fullVersionURL(of: track) else {
                        try await downloadFromYouTube(track)
                        return
                    }
                    link = full
                }
                // Zade offers each song at several sizes; use the one chosen in Settings.
                if track.source == .zade || track.source == .deezer {
                    link = AppSettings.shared.quality.zadeLink(link)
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

    /// Saves a Deezer song that Zade doesn't have from its YouTube upload, but keeps the
    /// Deezer title, artist, album, cover and lyrics, written into the MP3 as well.
    private func downloadFromYouTube(_ track: Track) async throws {
        guard let video = await DeezerService.youtubeVersion(of: track) else { throw DownloadError.onlyPreview }
        _ = try await ToolInstaller.shared.ytDLP()
        let bitrate = AppSettings.shared.quality.rawValue
        let name = "\(track.displayArtist) - \(track.displayName)"
        let file = try await YouTubeService.retryingAfterUpdate {
            try await Task.detached {
                try self.downloadYouTube(videoID: video.id, title: name, bitrate: bitrate)
            }.value
        }
        fileNames[track.id] = file.lastPathComponent
        let lyrics = await LyricsStore.shared.lyricsForDownload(track)
        await finishYouTubeDownload(track, lyrics: lyrics)
        active[track.id] = nil
        tracks.insert(track, at: 0)
        save()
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

    // MARK: yt-dlp downloads (YouTube fallback)

    /// Puts a song saved by yt-dlp on the Downloads page, so it plays in the app.
    /// `details` is the real song found on Deezer; without it the YouTube title and thumbnail are used.
    /// The length stays the video's, since that is what the file plays.
    @discardableResult
    func addYouTubeDownload(_ candidate: YouTubeCandidate, file: URL, details: Track? = nil) -> Track {
        let names = candidate.songAndArtist
        let track = Track(id: "youtube-" + candidate.id,
                          title: details?.title ?? names.song, artist: details?.artist ?? names.artist,
                          album: details?.album ?? "YouTube",
                          image: details?.image ?? "https://i.ytimg.com/vi/\(candidate.id)/hqdefault.jpg",
                          audio: candidate.id, duration: candidate.duration, source: .youtube)
        tracks.removeAll { $0.id == track.id }
        tracks.insert(track, at: 0)
        fileNames[track.id] = file.path.hasPrefix(Self.folder.path + "/") ? file.lastPathComponent : file.path
        active[track.id] = nil
        save()
        return track
    }

    /// Finds the real song on Deezer (title, artist, album, cover) and its lyrics for a
    /// YouTube download, then saves both. Used right after downloading, and from
    /// "Find Song Details & Lyrics" for songs downloaded earlier.
    @discardableResult
    func identifyYouTubeDownload(_ track: Track, youtubeTitle: String) async -> (track: Track, identified: Bool, hasLyrics: Bool) {
        let cleaned = LyricsStore.cleanYouTubeTitle(youtubeTitle)
        let artist = cleaned.artist.isEmpty ? track.displayArtist : cleaned.artist
        let details = await DeezerService.identify(artist: artist, title: cleaned.track,
                                                   youtubeTitle: youtubeTitle, duration: track.duration ?? 0)
        var updated = track
        if let details {
            // The length stays the video's, since that is what the file plays.
            updated = Track(id: track.id, title: details.title, artist: details.artist, album: details.album,
                            image: details.image ?? track.image, audio: track.audio,
                            duration: track.duration, source: .youtube)
            if let index = tracks.firstIndex(where: { $0.id == track.id }) { tracks[index] = updated }
            save()
        }

        // Look the lyrics up again with the new details; keep the old ones if none are found.
        var oldLyrics: String?
        if let file = localFile(for: updated) {
            let lyricsFile = Self.lyricsFile(for: file)
            oldLyrics = try? String(contentsOf: lyricsFile, encoding: .utf8)
            try? FileManager.default.removeItem(at: lyricsFile)
        }
        LyricsStore.shared.forget(updated)
        let lyrics = await LyricsStore.shared.lyricsForDownload(updated) ?? oldLyrics
        if lyrics != nil, lyrics == oldLyrics { LyricsStore.shared.forget(updated) } // show the restored ones
        await finishYouTubeDownload(updated, lyrics: lyrics)
        return (updated, details != nil, lyrics != nil)
    }

    /// Saves the lyrics beside a YouTube download (so they show offline), then writes the
    /// title, artist, album, cover and lyrics into the MP3 so other apps show them too.
    func finishYouTubeDownload(_ track: Track, lyrics: String?) async {
        guard let file = localFile(for: track) else { return }
        if let lyrics {
            try? lyrics.write(to: Self.lyricsFile(for: file), atomically: true, encoding: .utf8)
        }
        var cover: Data?
        if let image = track.image, let url = URL(string: image) {
            cover = try? await URLSession.shared.data(from: url).0
        }
        if file.pathExtension.lowercased() == "mp3" {
            // Older YouTube downloads were MP3s; they're tagged with ffmpeg when it's installed.
            let plainLyrics = lyrics.map(LyricsStore.plainText(fromSaved:))
            let (title, artist, album) = (track.displayName, track.displayArtist, track.displayAlbum)
            await Task.detached {
                try? Self.tagMP3(file, title: title, artist: artist, album: album, lyrics: plainLyrics, cover: cover)
            }.value
        } else {
            await Self.tagFile(file, track: track, lyrics: lyrics, cover: cover)
        }
    }

    /// Writes tags into an MP3 with ffmpeg. The audio is copied as is, not re-encoded.
    private nonisolated static func tagMP3(_ file: URL, title: String, artist: String, album: String,
                                           lyrics: String?, cover: Data?) throws {
        guard file.pathExtension.lowercased() == "mp3",
              let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
                .first(where: FileManager.default.isExecutableFile(atPath:)) else { return }
        let work = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        var arguments = ["-v", "error", "-y", "-i", file.path]
        if let cover {
            let coverFile = work.appending(path: "cover.jpg")
            try cover.write(to: coverFile)
            arguments += ["-i", coverFile.path, "-map", "0:a", "-map", "1",
                          "-metadata:s:v", "title=Album cover", "-metadata:s:v", "comment=Cover (front)"]
        } else {
            arguments += ["-map", "0:a"]
        }
        arguments += ["-c", "copy", "-id3v2_version", "3",
                      "-metadata", "title=\(title)", "-metadata", "artist=\(artist)"]
        if !album.isEmpty && album != "YouTube" { arguments += ["-metadata", "album=\(album)"] }
        if let lyrics { arguments += ["-metadata", "lyrics=\(lyrics)"] }
        let output = work.appending(path: "tagged.mp3")
        arguments.append(output.path)

        _ = try YouTubeService.runSync(URL(fileURLWithPath: ffmpeg), arguments)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: output)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }

    func hasYouTubeDownload(videoID: String) -> Bool { fileNames["youtube-" + videoID] != nil }

    /// Saved names are relative to the downloads folder; full paths (older YouTube downloads) are kept as is.
    private static func location(of fileName: String) -> URL {
        fileName.hasPrefix("/") ? URL(fileURLWithPath: fileName) : folder.appendingPathComponent(fileName)
    }

    /// Downloads one YouTube video's audio as MP3 into the downloads folder, with the other downloads.
    /// Blocks until yt-dlp finishes, so call it from a background task.
    /// `bitrate` is in kbps; pass AppSettings.shared.quality.rawValue.
    nonisolated func downloadYouTube(videoID: String, title: String, bitrate: Int = 320) throws -> URL {
        try Self.runYTDLPDownload(url: "https://www.youtube.com/watch?v=\(videoID)", title: title, bitrate: bitrate)
    }

    /// Downloads any link yt-dlp understands as MP3 into the downloads folder.
    /// Blocks until yt-dlp finishes, so call it from a background task.
    nonisolated static func download(url: String, title: String) throws -> URL {
        try runYTDLPDownload(url: url, title: title)
    }

    private nonisolated static func runYTDLPDownload(url: String, title: String, bitrate: Int = 320) throws -> URL {
        do {
            let file = try runYTDLPDownloadUnchecked(url: url, title: title, bitrate: bitrate)
            ServiceStatus.report(.youtube, error: nil)
            return file
        } catch {
            let error = YTDLPError.classify(error)
            // A video that can't be used says nothing about YouTube itself.
            if case YTDLPError.videoProblem = error { throw error }
            ServiceStatus.report(.youtube, error: error)
            throw error
        }
    }

    /// Saves YouTube's own AAC audio as an M4A, as it comes: no converting, so no ffmpeg needed.
    /// (YouTube's audio is about 128 kbps whatever the quality setting.) AVPlayer plays it,
    /// and tagging rewrites it as a standard M4A.
    private nonisolated static func runYTDLPDownloadUnchecked(url: String, title: String, bitrate: Int) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeTitle = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "_")
        // A free name, so another download of the same song (from Zade, say) isn't reused or replaced.
        var name = safeTitle, number = 2
        while files.fileExists(atPath: folder.appending(path: name + ".m4a").path)
                || files.fileExists(atPath: folder.appending(path: name + ".mp4").path) {
            name = "\(safeTitle) \(number)"
            number += 1
        }
        let output = try YouTubeService.runSync(try YouTubeService.ytDLPPath(), YouTubeService.withRuntime([
            "-f", "bestaudio[ext=m4a]/bestaudio[ext=mp4]", "--no-playlist", "--no-warnings",
            "--print", "after_move:filepath",
            "-o", "\(folder.path)/\(name).%(ext)s",
            url,
        ]))
        // yt-dlp prints where it saved the file.
        let printed = output.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) }
        let file = printed.map { URL(fileURLWithPath: $0) } ?? folder.appending(path: name + ".m4a")
        guard files.fileExists(atPath: file.path) else {
            throw YTDLPError.failed("the audio file wasn't saved")
        }
        try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        return file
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
    /// Also rewrites YouTube's streaming-style M4A as a standard one that every player reads.
    fileprivate static func tagFile(_ file: URL, track: Track, lyrics: String?, cover: Data? = nil) async {
        guard ["m4a", "mp4"].contains(file.pathExtension.lowercased()),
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
        if let cover {
            let art = AVMutableMetadataItem()
            art.identifier = .iTunesMetadataCoverArt
            art.value = cover as NSData
            art.dataType = (cover.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? kCMMetadataBaseDataType_PNG
                                                                         : kCMMetadataBaseDataType_JPEG) as String
            items.append(art)
        }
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

    /// ~/Library/Application Support/iMusic/Downloads: the app's own folder, so clearing
    /// the Downloads folder in Finder doesn't delete the songs.
    nonisolated static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "iMusic/Downloads", directoryHint: .isDirectory)
    }

    /// Where downloads were saved before.
    nonisolated private static var oldFolder: URL {
        URL.downloadsDirectory.appending(path: "iMusic", directoryHint: .isDirectory)
    }

    /// Moves songs (and their lyrics) from ~/Downloads/iMusic into the app's folder, once.
    /// Saved names are relative to the folder, so nothing else has to change.
    private static func moveFromOldFolder() {
        let files = FileManager.default
        guard let items = try? files.contentsOfDirectory(at: oldFolder, includingPropertiesForKeys: nil) else { return }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        for item in items where item.lastPathComponent != ".DS_Store" {
            let target = folder.appending(path: item.lastPathComponent)
            guard !files.fileExists(atPath: target.path) else { continue }
            try? files.moveItem(at: item, to: target)
        }
        // Remove the old folder if nothing of the person's own is left in it.
        let left = (try? files.contentsOfDirectory(atPath: oldFolder.path))?.filter { $0 != ".DS_Store" } ?? []
        if left.isEmpty { try? files.removeItem(at: oldFolder) }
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

/// Songs saved in the app's downloads folder. They play from the file, so they work offline.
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
                Button("Show Files in Finder", systemImage: "folder") { downloads.openFolder() }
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
