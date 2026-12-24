import Foundation
import AppKit
import Combine

/// Downloads songs straight into the user's Downloads folder.
/// Works for Zade and Jamendo, which give a direct audio file link.
/// YouTube songs can't be downloaded.
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    enum State: Equatable {
        case downloading
        case finished(URL)
        case failed(String)
    }

    /// Download state for each track, keyed by track ID.
    @Published private(set) var states: [String: State] = [:]

    private init() {}

    static func canDownload(_ track: Track) -> Bool { track.source != .youtube }

    func download(_ track: Track) {
        guard Self.canDownload(track), states[track.id] != .downloading,
              let url = URL(string: track.audio) else { return }
        states[track.id] = .downloading
        Task {
            do {
                let (tempFile, response) = try await URLSession.shared.download(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw URLError(.badServerResponse)
                }
                let name = "\(track.displayArtist) - \(track.displayName)"
                let destination = try Self.saveLocation(name: name, ext: Self.fileExtension(url: url, response: response))
                try FileManager.default.moveItem(at: tempFile, to: destination)
                states[track.id] = .finished(destination)
            } catch {
                states[track.id] = .failed(error.localizedDescription)
            }
        }
    }

    /// Selects the downloaded file in Finder.
    func reveal(_ track: Track) {
        if case .finished(let file) = states[track.id] {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    // MARK: Helpers

    /// A free file name in Downloads, adding " 2", " 3"… if the name is taken.
    private static func saveLocation(name: String, ext: String) throws -> URL {
        let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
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
}
