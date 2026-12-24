import SwiftUI

struct ContentView: View {
    private enum Page: Hashable {
        case search, home, genre(Genre)
    }

    @State private var page: Page? = .home
    @StateObject private var catalog = CatalogStore()
    @State private var searchedFor = ""

    @State private var query = ""
    @State private var zadeResults: [ZadeSong] = []
    @State private var jamendoResults: [JamendoTrack] = []
    @State private var status = ""
    @StateObject private var player = PlayerManager.shared

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Label("Search", systemImage: "magnifyingglass").tag(Page.search)
                Label("Home", systemImage: "house").tag(Page.home)
                Section("Genres") {
                    ForEach(Genre.all) { genre in
                        Label(genre.name, systemImage: genre.icon).tag(Page.genre(genre))
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 4) { searchField }
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
        } detail: {
            Group {
                switch page ?? .home {
                case .search: searchPage
                case .home: HomePage(catalog: catalog) { page = .genre($0) }
                case .genre(let genre): GenrePage(genre: genre, catalog: catalog).id(genre)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) { NowPlayingBar() }
        }
        .navigationTitle("iMusic")
        .tint(.musicAccent)
        .frame(minWidth: 860, minHeight: 560)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search songs", text: $query)
                .textFieldStyle(.plain)
                .onSubmit(submitSearch)
            if !query.isEmpty {
                Button(action: submitSearch) {
                    Image(systemName: "arrow.right.circle.fill").foregroundStyle(Color.musicAccent)
                }
                .buttonStyle(.plain)
                .help("Search")
                .accessibilityLabel("Search songs")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(.primary.opacity(0.08), in: Capsule())
        .padding(.horizontal, 10)
    }

    private func submitSearch() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        page = .search
        Task { await runSearch() }
    }

    private var searchPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(searchedFor.isEmpty ? "Search" : "Results for “\(searchedFor)”")
                        .font(.system(size: 32, weight: .bold))
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }

                if searchedFor.isEmpty {
                    Text("Browse Genres").font(.system(size: 19, weight: .bold))
                    GenreTiles { page = .genre($0) }
                } else {
                    Text("Jamendo").font(.system(size: 19, weight: .bold))
                    if jamendoResults.isEmpty {
                        Text(status == "Searching..." ? "Searching…" : "No songs found.")
                            .foregroundStyle(.secondary)
                    } else {
                        SongList(tracks: jamendoResults)
                    }
                    zadeSection
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
        }
    }

    // Same section and controls as before.
    @ViewBuilder private var zadeSection: some View {
        if !zadeResults.isEmpty {
            Text("Zade (streaming)").font(.system(size: 19, weight: .bold))
            ForEach(zadeResults) { song in
                HStack {
                    VStack(alignment: .leading) {
                        Text(song.title).font(.headline)
                        Text(song.artist).font(.subheadline)
                    }
                    Spacer()
                    Button("Play") {
                        player.play(urlString: song.stream_url, title: song.title)
                    }
                    Button("Download") {
                        Task { await download(song: song) }
                    }
                }
            }
        }
    }

    func runSearch() async {
        status = "Searching..."
        searchedFor = query
        // Collect errors so they aren't overwritten by the final summary.
        var errors: [String] = []
        do { zadeResults = try await ZadeService.search(query: query) }
        catch { errors.append("Zade failed: \(error.localizedDescription)") }
        do { jamendoResults = try await JamendoService.search(query: query) }
        catch { errors.append("Jamendo failed: \(error.localizedDescription)") }
        status = "Done. Zade: \(zadeResults.count), Jamendo: \(jamendoResults.count)"
        if !errors.isEmpty { status += " — " + errors.joined(separator: " | ") }
    }

    func download(song: ZadeSong) async {
        status = "Downloading \(song.title)..."
        do {
            _ = try DownloadManager.download(url: song.stream_url, title: song.title)
            status = "Saved to ~/Music/MusicApp"
        } catch {
            status = "Download failed: \(error.localizedDescription)"
        }
    }
}
