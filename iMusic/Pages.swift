import SwiftUI

/// Rows of cover art, one per genre.
struct HomePage: View {
    @ObservedObject var catalog: CatalogStore
    let known: [Track]
    let openGenre: (Genre) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text("Home")
                    .font(.system(size: 32, weight: .bold))
                    .padding(.horizontal, 28)
                PersonalShelves(known: known)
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
    /// Song covers to show instead of drawn artwork.
    var covers: [String] = []
    /// A photo chosen for a playlist; shown instead of everything else.
    var photo: URL? = nil
    /// When set, the cover can be clicked to change it.
    var onEdit: (() -> Void)? = nil
    @State private var hoveringCover = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 24) {
            Group {
                if let photo, let image = NSImage(contentsOf: photo) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if covers.isEmpty {
                    CollectionCover(title: title, icon: icon, fallback: gradient)
                } else {
                    MosaicCover(covers: covers)
                }
            }
                .frame(width: 190, height: 190)
                .overlay {
                    if let onEdit {
                        Button(action: onEdit) {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(.black.opacity(hoveringCover ? 0.4 : 0))
                                .overlay {
                                    if hoveringCover {
                                        Label("Edit", systemImage: "pencil")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hoveringCover = $0 }
                        .animation(.easeOut(duration: 0.15), value: hoveringCover)
                        .help("Change the icon or photo")
                        .accessibilityLabel("Edit cover")
                    }
                }
                .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
                .accessibilityHidden(onEdit == nil) // the title is right beside it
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
                    CollectionCover(title: genre.name, icon: genre.icon, fallback: genre.gradient, isTile: true)
                        .frame(height: 112)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
