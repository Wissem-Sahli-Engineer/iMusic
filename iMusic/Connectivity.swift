import Foundation
import Network
import Combine

/// Whether the Mac is online. When the connection comes back, `reconnects` goes up,
/// and anything that failed to load (Home rows, lyrics, covers, search) tries again by itself.
final class Connectivity: ObservableObject {
    static let shared = Connectivity()

    @Published private(set) var isOnline = true
    /// Counts the times the connection came back.
    @Published private(set) var reconnects = 0

    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.update(online) }
        }
        monitor.start(queue: DispatchQueue(label: "iMusic.connectivity"))
    }

    private func update(_ online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        if online { reconnects += 1 }
    }

    /// True for errors that mean "no internet", as opposed to a service being down.
    static func isOfflineError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return ["offline", "not connected", "network connection was lost", "no internet"].contains { lower.contains($0) }
    }

    /// A short, plain explanation of a loading error.
    static func friendly(_ message: String) -> String {
        let lower = message.lowercased()
        if isOfflineError(message) { return "Check your internet connection. This will load again by itself when you’re back online." }
        if lower.contains("timed out") { return "The music service took too long to answer. Try again in a moment." }
        if lower.contains("could not connect") || lower.contains("cannot find") || lower.contains("hostname") {
            return "The music service can’t be reached right now. Try again in a moment."
        }
        if lower.contains("yt-dlp") { return message }
        return "Something went wrong while loading. Try again in a moment."
    }
}
