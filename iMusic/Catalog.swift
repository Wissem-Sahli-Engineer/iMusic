import SwiftUI
import Combine

/// A genre page. The songs come from Zade, with Jamendo as backup.
struct Genre: Identifiable, Hashable {
    let name: String
    let icon: String
    let hue: Double
    var id: String { name }

    var gradient: LinearGradient {
        LinearGradient(
            colors: [Color(hue: hue, saturation: 0.62, brightness: 0.95),
                     Color(hue: hue, saturation: 0.85, brightness: 0.62)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    static let all: [Genre] = [
        Genre(name: "Pop", icon: "star", hue: 0.94),
        Genre(name: "Rock", icon: "guitars", hue: 0.01),
        Genre(name: "Electronic", icon: "waveform", hue: 0.55),
        Genre(name: "Jazz", icon: "music.quarternote.3", hue: 0.09),
        Genre(name: "Hip Hop", icon: "beats.headphones", hue: 0.76),
        Genre(name: "Classical", icon: "pianokeys", hue: 0.62),
        Genre(name: "Chill", icon: "leaf", hue: 0.42),
        Genre(name: "Acoustic", icon: "music.mic", hue: 0.13),
    ]
}

/// Loads each genre once and keeps it while the app is open.
/// Songs come from Zade; Jamendo is used only if Zade fails or finds nothing.
final class CatalogStore: ObservableObject {
    enum Shelf {
        case loading
        case loaded([Track])
        case failed(String)
    }

    @Published private(set) var shelves: [String: Shelf] = [:]

    func load(_ genre: Genre, retry: Bool = false) {
        if shelves[genre.id] != nil, !retry { return }
        shelves[genre.id] = .loading
        Task {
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
}
