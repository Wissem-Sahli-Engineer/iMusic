import Foundation

enum DownloadManager {
    /// Requires: brew install yt-dlp ffmpeg
    static func download(url: String, title: String) throws -> URL {
        let musicDir = FileManager.default
            .urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MusicApp", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let safeTitle = title.replacingOccurrences(of: "/", with: "_")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp")
        process.arguments = [
            "-x", "--audio-format", "mp3",
            "-o", "\(musicDir.path)/\(safeTitle).%(ext)s",
            url
        ]
        try process.run()
        process.waitUntilExit()
        return musicDir.appendingPathComponent("\(safeTitle).mp3")
    }
}
