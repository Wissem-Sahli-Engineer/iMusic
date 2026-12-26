import SwiftUI

struct ContentView: View {
    private enum Page: Hashable {
        case search, settings, youtube, home, liked, myMusic, downloads, stats, playlist(Playlist.ID), genre(Genre), detail(Navigator.Destination)
    }

    @Environment(\.openWindow) private var openWindow
    @State private var page: Page? = .home
    /// Where Back goes from an artist or album page.
    @State private var trail: [Page] = []
    @StateObject private var catalog = CatalogStore()
    @State private var searchedFor = ""

    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    /// Keeps suggestions open while the pointer is on them, so a click reaches them.
    @State private var hoveringSuggestions = false
    @State private var myResults: [Track] = []
    @State private var zadeResults: [Track] = []
    @State private var youtubeResults: [Track] = []
    @State private var jamendoResults: [Track] = []
    @State private var deezerResults: [Track] = []
    @State private var isSearching = false
    @State private var status = ""
    /// No service could be reached for the last search.
    @State private var searchFailed = false
    @ObservedObject private var connection = Connectivity.shared
    @ObservedObject private var share = ShareCenter.shared
    @StateObject private var player = PlayerManager.shared
    @ObservedObject private var lyrics = LyricsScreen.shared
    @ObservedObject private var playlists = PlaylistStore.shared
    @AppStorage("showsQueue") private var showsQueue = false

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                Label("YouTube", systemImage: "play.rectangle").tag(Page.youtube)
                Label("Home", systemImage: "house").tag(Page.home)
                Section("Library") {
                    Label("Liked Songs", systemImage: "heart").tag(Page.liked)
                    Label("My Music", systemImage: "music.note").tag(Page.myMusic)
                    Label("Downloads", systemImage: "arrow.down.circle").tag(Page.downloads)
                    Label("Your Stats", systemImage: "chart.bar.xaxis").tag(Page.stats)
                }
                Section("Playlists") {
                    ForEach(playlists.playlists) { playlist in
                        PlaylistLabel(playlist: playlist).tag(Page.playlist(playlist.id))
                    }
                    Button { playlists.startNew() } label: {
                        Label("New Playlist…", systemImage: "plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Section("Genres") {
                    ForEach(Genre.all) { genre in
                        Label(genre.name, systemImage: genre.icon).tag(Page.genre(genre))
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 4) {
                VStack(spacing: 6) {
                    searchField
                    if isSearchFocused || hoveringSuggestions {
                        SearchSuggestions(query: query) { text in
                            query = text
                            hoveringSuggestions = false
                            submitSearch()
                        }
                        .onHover { hoveringSuggestions = $0 }
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: isSearchFocused)
            }
            // Sidebar icons use the app colour from Settings, not the Mac's accent colour.
            .listItemTint(.fixed(Color.musicAccent))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarSettingsButton(isSelected: page == .settings) { page = .settings }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
        } detail: {
            HStack(spacing: 0) {
            Group {
                switch page ?? .home {
                case .search: searchPage
                case .youtube: YouTubeSearchPage()
                case .settings: SettingsView()
                case .home: HomePage(catalog: catalog, known: knownSongs, openDownloads: { page = .downloads }) { page = .genre($0) }
                case .liked: LikedSongsPage()
                case .myMusic: MyMusicPage()
                case .downloads: DownloadsPage()
                case .stats: StatsPage()
                case .playlist(let id): PlaylistPage(id: id).id(id)
                case .genre(let genre): GenrePage(genre: genre, catalog: catalog).id(genre)
                case .detail(let destination):
                    DestinationPage(destination: destination, known: knownSongs) {
                        page = trail.popLast() ?? .home
                    }
                    .id(destination)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(lyrics.isOpen) // the page behind the lyrics
            .overlay {
                if lyrics.isOpen { LyricsPage().transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(.easeInOut(duration: 0.3), value: lyrics.isOpen)
            .onChange(of: page) {
                if page == .youtube, !searchedFor.isEmpty, YouTubeSearchModel.shared.searchedFor != searchedFor {
                    YouTubeSearchModel.shared.search(searchedFor)
                }
                lyrics.isOpen = false
                isSearchFocused = false
                if case .detail = page {} else { trail = [] }
            }
            .onReceive(NotificationCenter.default.publisher(for: .showSettings)) { _ in page = .settings }
            // Back online: a search that couldn't reach anything runs again.
            .onChange(of: connection.reconnects) {
                if searchFailed, !searchedFor.isEmpty { Task { await runSearch(searchedFor) } }
            }
            .onReceive(Navigator.shared.opened) { destination in
                lyrics.isOpen = false
                if page == .detail(destination) { return }
                trail.append(page ?? .home)
                page = .detail(destination)
            }

            if showsQueue {
                Divider()
                QueuePanel().frame(width: 270)
            }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { NowPlayingBar() }
            .overlay(alignment: .bottomTrailing) { youtubePanel }
            // Service problems and short messages, above everything, lyrics included.
            .overlay(alignment: .top) { NoticeStack().padding(.horizontal, 20) }
        }
        .navigationTitle("iMusic")
        .sheet(item: $share.request) { ShareSheet(request: $0) }
        .sheet(isPresented: Binding(get: { playlists.customizing != nil },
                                    set: { if !$0 { playlists.customizing = nil } })) {
            if let id = playlists.customizing { PlaylistCustomizer(id: id) }
        }
        .alert(isRenaming ? "Rename Playlist" : "New Playlist", isPresented: isNaming) {
            TextField("Name", text: $playlists.nameField)
            Button(isRenaming ? "Rename" : "Create") {
                if let made = playlists.finishNaming(), made.tracks.isEmpty { page = .playlist(made.id) }
            }
            Button("Cancel", role: .cancel) { playlists.naming = nil }
        }
        .confirmationDialog("Delete “\(playlists.deleting?.name ?? "")”?", isPresented: isDeleting,
                            presenting: playlists.deleting) { playlist in
            Button("Delete Playlist", role: .destructive) {
                if page == .playlist(playlist.id) { page = .home }
                playlists.delete(playlist)
            }
        } message: { _ in Text("The songs themselves are not deleted.") }
        .tint(.musicAccent)
        .frame(minWidth: 860, minHeight: 560)
        .onAppear {
            MiniPlayerController.shared.openMainWindow = { openWindow(id: "main") }
            MiniPlayerController.shared.start()
            DispatchQueue.main.async { isSearchFocused = false }
        }
    }

    /// Every song the app already has, the person's own first. Used for artist and album pages.
    private var knownSongs: [Track] {
        let shelves = catalog.shelves.values.flatMap { shelf -> [Track] in
            if case .loaded(let tracks) = shelf { tracks } else { [] }
        }
        return MyMusic.shared.tracks + DownloadManager.shared.tracks + LikedSongs.shared.tracks
            + playlists.playlists.flatMap(\.tracks) + PlayHistory.shared.entries.map(\.track)
            + player.queue + zadeResults + jamendoResults + shelves
    }

    private var isRenaming: Bool {
        if case .rename = playlists.naming { true } else { false }
    }

    private var isNaming: Binding<Bool> {
        Binding { playlists.naming != nil } set: { if !$0 { playlists.naming = nil } }
    }

    private var isDeleting: Binding<Bool> {
        Binding { playlists.deleting != nil } set: { if !$0 { playlists.deleting = nil } }
    }

    /// While the lyrics cover the window nothing is highlighted, so clicking any row,
    /// even the page underneath (say Home), closes the lyrics like a back button.
    private var sidebarSelection: Binding<Page?> {
        Binding {
            lyrics.isOpen ? nil : page
        } set: { newPage in
            guard let newPage else { return }
            lyrics.isOpen = false
            page = newPage
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search songs", text: $query)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .onReceive(Shortcuts.search) { isSearchFocused = true }
                .onSubmit(submitSearch)
                .onExitCommand { isSearchFocused = false }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
                .accessibilityLabel("Clear search")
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
        SearchHistory.shared.add(query)
        page = .search
        lyrics.isOpen = false
        isSearchFocused = false // so the space bar plays and pauses again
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

                resultSection("My Music", myResults)

                if searchedFor.isEmpty {
                    Text("Browse Genres").font(.system(size: 19, weight: .bold))
                    GenreTiles { page = .genre($0) }
                } else if isSearching {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else if searchFailed {
                    LoadError(message: connection.isOnline ? "could not connect" : "offline") {
                        Task { await runSearch(searchedFor) }
                    }
                } else if zadeResults.isEmpty && deezerResults.isEmpty && youtubeResults.isEmpty && jamendoResults.isEmpty {
                    if myResults.isEmpty { Text("No songs found.").foregroundStyle(.secondary) }
                } else {
                    resultSection("Songs", zadeResults)
                    resultSection("From Deezer", deezerResults)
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
        if player.isYouTube {
            YouTubePlayerView(player: player.youtube)
                .frame(width: 320, height: 180)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                .padding(.trailing, 20)
                .padding(.bottom, 92)
        }
    }

    /// Zade and Deezer are searched first. Only if both find nothing are YouTube and Jamendo tried.
    func runSearch(_ again: String? = nil) async {
        let text = (again ?? query).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        searchedFor = text
        isSearching = true
        defer { isSearching = false }
        status = ""
        searchFailed = false
        myResults = MyMusic.shared.search(text)
        zadeResults = []
        youtubeResults = []
        jamendoResults = []
        deezerResults = []

        // Collect errors so they can be shown under the title.
        var errors: [String] = []
        // Zade and Deezer are searched at the same time.
        async let zade = ZadeService.search(query: text)
        async let deezer = DeezerService.search(query: text)
        do { zadeResults = try await zade }
        catch { errors.append("Zade failed: \(error.localizedDescription)") }
        do {
            // Leave out songs Zade already found, so nothing is listed twice.
            let onZade = Set(zadeResults.map(Self.songKey))
            deezerResults = try await deezer.filter { !onZade.contains(Self.songKey($0)) }
        } catch { errors.append("Deezer failed: \(error.localizedDescription)") }

        if zadeResults.isEmpty && deezerResults.isEmpty {
            async let youtube = YouTubeService.search(query: text)
            async let jamendo = JamendoService.search(query: text)
            do { youtubeResults = try await youtube }
            catch { errors.append("YouTube failed: \(error.localizedDescription)") }
            do { jamendoResults = try await jamendo }
            catch { errors.append("Jamendo failed: \(error.localizedDescription)") }
        }

        // Services that were asked and could fail (the YouTube API is skipped without a key).
        let tried = zadeResults.isEmpty && deezerResults.isEmpty ? (YouTubeService.isConfigured ? 4 : 3) : 2
        let nothingFound = zadeResults.isEmpty && deezerResults.isEmpty && youtubeResults.isEmpty && jamendoResults.isEmpty
        searchFailed = errors.count >= tried || (nothingFound && !errors.isEmpty && !connection.isOnline)
        if searchFailed {
            // Nothing could be reached; the page shows a message and searches again once online.
            status = ""
            return
        }
        // Some services failed: say which, plainly, without the raw error.
        let failedNames = errors.compactMap { $0.components(separatedBy: " failed").first }
        status = failedNames.isEmpty ? "" :
            "\(ListFormatter.localizedString(byJoining: failedNames)) couldn’t be reached, so some songs may be missing."
        // Nothing found anywhere: go straight to YouTube with the same search.
        if zadeResults.isEmpty && deezerResults.isEmpty && jamendoResults.isEmpty && youtubeResults.isEmpty
            && myResults.isEmpty && page == .search {
            YouTubeSearchModel.shared.search(text)
            page = .youtube
        }
    }

    /// Title and artist in lowercase, used to spot the same song from two services.
    private static func songKey(_ track: Track) -> String {
        "\(track.displayName.lowercased())|\(track.displayArtist.lowercased())"
    }
}

/// "Settings" pinned to the bottom of the sidebar. Looks and highlights like a sidebar row.
private struct SidebarSettingsButton: View {
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill")
                    .foregroundStyle(Color.musicAccent)
                    .frame(width: 20)
                Text("Settings")
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.musicAccent.opacity(0.22)
                          : hovering ? Color.primary.opacity(0.08) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider().padding(.horizontal, 12) }
        .help("Appearance, app color, window size and download quality (⌘,)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
