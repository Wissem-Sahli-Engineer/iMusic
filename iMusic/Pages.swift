import SwiftUI

/// Rows of cover art, one per genre.
struct HomePage: View {
    @ObservedObject var catalog: CatalogStore
    let known: [Track]
    var openDownloads: () -> Void = {}
    let openGenre: (Genre) -> Void
    @ObservedObject private var connection = Connectivity.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text("Home")
                    .font(.system(size: 32, weight: .bold))
                    .padding(.horizontal, 28)
                if !connection.isOnline { OfflineBanner(openDownloads: openDownloads) }
                RecommendationShelves()
                PersonalShelves(known: known)
                ForEach(Genre.all) { genre in
                    shelf(genre).task { catalog.load(genre) }
                }
            }
            .padding(.vertical, 20)
            .animation(.easeInOut(duration: 0.25), value: connection.isOnline)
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
            case .failed where !connection.isOnline:
                OfflineShelf()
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
    /// Shows a button that downloads every song, for offline listening.
    var canDownloadAll = false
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
                    if canDownloadAll { DownloadAllButton(tracks: tracks) }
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

/// Downloads a whole playlist, showing how far along it is.
struct DownloadAllButton: View {
    let tracks: [Track]
    @ObservedObject private var downloads = DownloadManager.shared

    private var saveable: [Track] { tracks.filter { $0.source != .file && DownloadManager.canDownload($0) } }
    private var saved: Int { saveable.filter { if case .finished = downloads.state(of: $0) { true } else { false } }.count }
    private var working: Int {
        saveable.filter { downloads.state(of: $0) == .downloading || downloads.isQueued($0) }.count
    }
    private var failed: Int {
        saveable.filter { if case .failed = downloads.state(of: $0) { true } else { false } }.count
    }

    var body: some View {
        Group {
            if working > 0 {
                Button { downloads.cancelQueued(tracks) } label: {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("\(saved) of \(saveable.count)")
                        Image(systemName: "stop.fill").font(.system(size: 9))
                    }
                    .frame(minWidth: 84)
                }
                .buttonStyle(.bordered)
                .help("Downloading. Click to stop the songs that haven't started yet.")
            } else if !saveable.isEmpty, saved == saveable.count {
                Label("Downloaded", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.musicAccent)
                    .font(.system(size: 13, weight: .medium))
                    .help("Every song here plays offline.")
            } else {
                Button { downloads.downloadAll(tracks) } label: {
                    Label(failed > 0 ? "Retry \(failed)" : saved > 0 ? "Download Rest" : "Download",
                          systemImage: "arrow.down.circle").frame(minWidth: 84)
                }
                .buttonStyle(.bordered)
                .help(failed > 0 ? "\(failed) songs couldn’t download. Click to try them again."
                                 : "Download every song here so it plays offline.")
            }
        }
        .accessibilityLabel(working > 0 ? "Downloading \(saved) of \(saveable.count). Stop" : "Download all songs")
    }
}

struct LoadError: View {
    let message: String
    let retry: () -> Void
    @ObservedObject private var connection = Connectivity.shared

    private var offline: Bool { !connection.isOnline || Connectivity.isOfflineError(message) }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: offline ? "wifi.slash" : "exclamationmark.icloud")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.musicAccent)
                .frame(width: 42, height: 42)
                .background(Color.musicAccent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(offline ? "You’re Offline" : "Couldn’t Load This").font(.system(size: 14, weight: .semibold))
                Text(Connectivity.friendly(offline ? "offline" : message))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            // Offline, it reloads by itself once the connection is back.
            if connection.isOnline {
                Button("Try Again", action: retry).buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: 560, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .help(message)
        .accessibilityElement(children: .combine)
    }
}

/// Grey covers in place of a row that can't load while offline.
struct OfflineShelf: View {
    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ForEach(0..<6, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.06))
                        .frame(width: 168, height: 168)
                        .overlay { Image(systemName: "wifi.slash").font(.system(size: 18)).foregroundStyle(.quaternary) }
                    RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.06)).frame(width: 120, height: 10)
                    RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.04)).frame(width: 80, height: 10)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: 222, alignment: .topLeading)
        .clipped()
        .accessibilityLabel("Waiting for an internet connection")
    }
}

/// Shown at the top of Home while offline.
struct OfflineBanner: View {
    let openDownloads: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(Color.musicAccent.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("You’re Offline").font(.system(size: 15, weight: .semibold))
                Text("Your downloads and My Music still play. Everything here comes back by itself when you’re online.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Go to Downloads", action: openDownloads).buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 28)
        .transition(.move(edge: .top).combined(with: .opacity))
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
