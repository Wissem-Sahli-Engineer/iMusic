import SwiftUI

struct ContentView: View {
    private enum Page: Hashable {
        case search, home, liked, downloads, genre(Genre)
    }

    @Environment(\.openWindow) private var openWindow
    @State private var page: Page? = .home
    @StateObject private var catalog = CatalogStore()
    @State private var searchedFor = ""

    @State private var query = ""
    @State private var zadeResults: [Track] = []
    @State private var youtubeResults: [Track] = []
    @State private var jamendoResults: [Track] = []
    @State private var isSearching = false
    @State private var status = ""
    @StateObject private var player = PlayerManager.shared
    @ObservedObject private var lyrics = LyricsScreen.shared

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Label("Search", systemImage: "magnifyingglass").tag(Page.search)
                Label("Home", systemImage: "house").tag(Page.home)
                Section("Library") {
                    Label("Liked Songs", systemImage: "heart").tag(Page.liked)
                    Label("Downloads", systemImage: "arrow.down.circle").tag(Page.downloads)
                }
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
                case .liked: LikedSongsPage()
                case .downloads: DownloadsPage()
                case .genre(let genre): GenrePage(genre: genre, catalog: catalog).id(genre)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(lyrics.isOpen) // the page behind the lyrics
            .overlay {
                if lyrics.isOpen { LyricsPage().transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(.easeInOut(duration: 0.3), value: lyrics.isOpen)
            .onChange(of: page) { lyrics.isOpen = false }
            .safeAreaInset(edge: .bottom, spacing: 0) { NowPlayingBar() }
            .overlay(alignment: .bottomTrailing) { youtubePanel }
        }
        .navigationTitle("iMusic")
        .tint(.musicAccent)
        .frame(minWidth: 860, minHeight: 560)
        .onAppear {
            MiniPlayerController.shared.openMainWindow = { openWindow(id: "main") }
            MiniPlayerController.shared.start()
        }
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
        lyrics.isOpen = false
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
                } else if isSearching {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else if zadeResults.isEmpty && youtubeResults.isEmpty && jamendoResults.isEmpty {
                    Text("No songs found.").foregroundStyle(.secondary)
                } else {
                    resultSection("Songs", zadeResults)
                    resultSection("From YouTube", youtubeResults)
                    resultSection("From Jamendo", jamendoResults)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
        }
    }

    @ViewBuilder
    private func resultSection(_ title: String, _ tracks: [Track]) -> some View {
        if !tracks.isEmpty {
            Text(title).font(.system(size: 19, weight: .bold))
            SongList(tracks: tracks)
        }
    }

    /// YouTube's terms require its player to stay visible, so YouTube songs
    /// play in this small video panel above the now-playing bar.
    @ViewBuilder private var youtubePanel: some View {
        if player.currentTrack?.source == .youtube {
            YouTubePlayerView(player: player.youtube)
                .frame(width: 320, height: 180)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                .padding(.trailing, 20)
                .padding(.bottom, 92)
        }
    }

    /// Zade is searched first. Only if it finds nothing are YouTube and Jamendo tried.
    func runSearch() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        searchedFor = text
        isSearching = true
        defer { isSearching = false }
        status = ""
        zadeResults = []
        youtubeResults = []
        jamendoResults = []

        // Collect errors so they can be shown under the title.
        var errors: [String] = []
        do { zadeResults = try await ZadeService.search(query: text) }
        catch { errors.append("Zade failed: \(error.localizedDescription)") }

        if zadeResults.isEmpty {
            async let youtube = YouTubeService.search(query: text)
            async let jamendo = JamendoService.search(query: text)
            do { youtubeResults = try await youtube }
            catch { errors.append("YouTube failed: \(error.localizedDescription)") }
            do { jamendoResults = try await jamendo }
            catch { errors.append("Jamendo failed: \(error.localizedDescription)") }
        }

        status = errors.joined(separator: " | ")
    }
}
