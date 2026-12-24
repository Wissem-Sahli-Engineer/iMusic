import SwiftUI

/// Rows of cover art, one per genre.
struct HomePage: View {
    @ObservedObject var catalog: CatalogStore
    let openGenre: (Genre) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text("Home")
                    .font(.system(size: 32, weight: .bold))
                    .padding(.horizontal, 28)
                ForEach(Genre.all) { genre in
                    shelf(genre).task { catalog.load(genre) }
                }
            }
            .padding(.vertical, 20)
        }
    }

    private func shelf(_ genre: Genre) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { openGenre(genre) } label: {
                HStack(spacing: 5) {
                    Text(genre.name).font(.system(size: 19, weight: .bold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 28)

            switch catalog.shelves[genre.id] {
            case .loaded(let tracks) where !tracks.isEmpty:
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(tracks) { TrackCard(track: $0, tracks: tracks) }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 6)
                }
                .frame(height: 222)
            case .loaded:
                Text("No songs found.").foregroundStyle(.secondary).padding(.horizontal, 28)
            case .failed(let message):
                LoadError(message: message) { catalog.load(genre, retry: true) }
                    .padding(.horizontal, 28)
            case .loading, nil:
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 222)
            }
        }
    }
}

/// One genre: a coloured header, play controls and its songs.
struct GenrePage: View {
    let genre: Genre
    @ObservedObject var catalog: CatalogStore

    private var tracks: [Track] {
        if case .loaded(let tracks) = catalog.shelves[genre.id] { return tracks }
        return []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                CollectionHeader(title: genre.name, icon: genre.icon, gradient: genre.gradient,
                                 subtitle: "\(tracks.count) songs from \(tracks.first?.source.label ?? "Zade")",
                                 tracks: tracks)

                switch catalog.shelves[genre.id] {
                case .loaded(let tracks):
                    if tracks.isEmpty {
                        Text("No songs found.").foregroundStyle(.secondary)
                    } else {
                        SongList(tracks: tracks)
                    }
                case .failed(let message):
                    LoadError(message: message) { catalog.load(genre, retry: true) }
                case .loading, nil:
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(28)
        }
        .task(id: genre) { catalog.load(genre) }
    }
}

/// Large tile, title and Play / Shuffle buttons at the top of a song list.
struct CollectionHeader: View {
    let title: String
    let icon: String
    let gradient: LinearGradient
    let subtitle: String
    let tracks: [Track]

    var body: some View {
        HStack(alignment: .bottom, spacing: 24) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(gradient)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 64, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .frame(width: 190, height: 190)
                .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 32, weight: .bold))
                Text(subtitle).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button { play(tracks) } label: {
                        Label("Play", systemImage: "play.fill").frame(width: 84)
                    }
                    Button { play(tracks.shuffled()) } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(width: 84)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(tracks.isEmpty)
                .padding(.top, 10)
            }
        }
    }

    private func play(_ list: [Track]) {
        if let first = list.first { PlayerManager.shared.play(first, in: list) }
    }
}

struct LoadError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Label(message, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
            Button("Try Again", action: retry)
        }
    }
}

/// Coloured tiles shown before the first search.
struct GenreTiles: View {
    let openGenre: (Genre) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 16)], spacing: 16) {
            ForEach(Genre.all) { genre in
                Button { openGenre(genre) } label: {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(genre.gradient)
                        .frame(height: 112)
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: genre.icon)
                                .font(.system(size: 40))
                                .foregroundStyle(.white.opacity(0.35))
                                .padding(14)
                        }
                        .overlay(alignment: .bottomLeading) {
                            Text(genre.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(12)
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }
}
