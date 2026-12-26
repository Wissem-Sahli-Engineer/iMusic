import SwiftUI
import Combine

/// Past searches, newest first, kept on this Mac.
final class SearchHistory: ObservableObject {
    static let shared = SearchHistory()
    private static let key = "searchHistory"
    private static let limit = 15

    @Published private(set) var searches: [String]

    private init() {
        searches = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    func add(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        searches.removeAll { $0.caseInsensitiveCompare(text) == .orderedSame }
        searches.insert(text, at: 0)
        if searches.count > Self.limit { searches.removeLast(searches.count - Self.limit) }
        save()
    }

    func remove(_ text: String) {
        searches.removeAll { $0 == text }
        save()
    }

    func clear() {
        searches = []
        save()
    }

    private func save() { UserDefaults.standard.set(searches, forKey: Self.key) }
}

/// Shown under the sidebar's search field: recent searches when it's empty,
/// then matching past searches and songs from Deezer while typing.
struct SearchSuggestions: View {
    let query: String
    /// Runs a search for the picked text.
    let pick: (String) -> Void
    @ObservedObject private var history = SearchHistory.shared
    @State private var songs: [Track] = []

    private var text: String { query.trimmingCharacters(in: .whitespaces) }

    private var pastMatches: [String] {
        guard !text.isEmpty else { return Array(history.searches.prefix(6)) }
        return history.searches.filter {
            $0.localizedCaseInsensitiveContains(text) && $0.caseInsensitiveCompare(text) != .orderedSame
        }.prefix(3).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if text.isEmpty, !history.searches.isEmpty {
                HStack {
                    Text("Recent Searches").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { history.clear() }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.musicAccent)
                }
                .padding(.horizontal, 8).padding(.bottom, 2)
            }
            ForEach(pastMatches, id: \.self) { past in
                SuggestionRow(icon: "clock.arrow.circlepath", title: past, subtitle: nil, image: nil) { pick(past) }
                    .contextMenu { Button("Remove from Recent Searches") { history.remove(past) } }
            }
            ForEach(songs) { song in
                SuggestionRow(icon: nil, title: song.displayName, subtitle: song.displayArtist, image: song.image) {
                    pick("\(song.displayName) \(song.displayArtist)")
                }
            }
        }
        .padding(6)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
        .padding(.horizontal, 10)
        .opacity(pastMatches.isEmpty && songs.isEmpty ? 0 : 1)
        .frame(height: pastMatches.isEmpty && songs.isEmpty ? 0 : nil)
        .task(id: text) { await findSongs() }
    }

    /// Waits for a pause in typing, then asks Deezer for a few matching songs.
    private func findSongs() async {
        guard text.count >= 2 else { songs = []; return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let found = (try? await DeezerService.search(query: text, limit: 6)) ?? []
        guard !Task.isCancelled else { return }
        // One per song title, since Deezer often lists the same song on several albums.
        var seen = Set<String>()
        songs = found.filter { seen.insert("\($0.displayName.lowercased())|\($0.displayArtist.lowercased())").inserted }
            .prefix(4).map { $0 }
    }
}

private struct SuggestionRow: View {
    let icon: String?
    let title: String
    let subtitle: String?
    let image: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon).foregroundStyle(.secondary).frame(width: 26)
                } else {
                    Artwork(urlString: image, cornerRadius: 4).frame(width: 26, height: 26)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 12))
                    if let subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(subtitle.map { "\(title), \($0)" } ?? title)
    }
}
