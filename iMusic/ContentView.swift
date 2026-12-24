import SwiftUI

struct ContentView: View {
    @State private var query = ""
    @State private var zadeResults: [ZadeSong] = []
    @State private var jamendoResults: [JamendoTrack] = []
    @State private var status = ""
    @StateObject private var player = PlayerManager.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TextField("Search songs...", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button("Search") { Task { await runSearch() } }
            }

            Text("Now playing: \(player.nowPlaying)").font(.caption)

            if !status.isEmpty {
                Text(status).font(.caption).foregroundColor(.secondary)
            }

            List {
                Section("Zade (streaming)") {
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
                Section("Jamendo (legal fallback)") {
                    ForEach(jamendoResults) { track in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(track.name).font(.headline)
                                Text(track.artist_name).font(.subheadline)
                            }
                            Spacer()
                            Button("Play") {
                                player.play(urlString: track.audio, title: track.name)
                            }
                        }
                    }
                }
            }
        }
        .padding()
        .frame(minWidth: 600, minHeight: 500)
    }

    func runSearch() async {
        status = "Searching..."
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
