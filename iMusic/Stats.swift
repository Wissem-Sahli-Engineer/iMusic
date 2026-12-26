import SwiftUI
import Charts

/// Listening numbers for a stretch of time, worked out from the play log.
struct ListeningSummary {
    enum Period: String, CaseIterable, Identifiable {
        case month = "This Month", year = "This Year", all = "All Time"
        var id: Self { self }

        /// From when, or nil for all time.
        var start: Date? {
            let calendar = Calendar.current
            switch self {
            case .month: return calendar.dateInterval(of: .month, for: .now)?.start
            case .year: return calendar.dateInterval(of: .year, for: .now)?.start
            case .all: return nil
            }
        }

        /// "December 2026", "2026" or "All Time", for titles and the shared picture.
        var title: String {
            switch self {
            case .month: Date.now.formatted(.dateTime.month(.wide).year())
            case .year: Date.now.formatted(.dateTime.year())
            case .all: "All Time"
            }
        }
    }

    struct Song: Identifiable {
        let id: String
        let title: String
        let artist: String
        let image: String?
        let plays: Int
        let minutes: Int
    }

    struct Artist: Identifiable {
        var id: String { name }
        let name: String
        let image: String?
        let minutes: Int
        let plays: Int
    }

    struct Bar: Identifiable {
        let id: Int
        let label: String
        let minutes: Int
    }

    let period: Period
    let minutes: Int
    let songCount: Int
    let artistCount: Int
    let topSongs: [Song]
    let topArtists: [Artist]
    /// Minutes for each hour of the day, 0 to 23.
    let hours: [Bar]
    /// Minutes for each day of this month, or each month of the year, or each year.
    let timeline: [Bar]

    var isEmpty: Bool { minutes == 0 }

    /// "Night owl", "Morning listener"… from the busiest hours.
    var listenerType: String {
        guard let busiest = hours.max(by: { $0.minutes < $1.minutes }), busiest.minutes > 0 else { return "" }
        switch busiest.id {
        case 5..<12: return "Morning listener"
        case 12..<18: return "Afternoon listener"
        case 18..<23: return "Evening listener"
        default: return "Night owl"
        }
    }

    init(_ plays: [PlayHistory.Play], period: Period) {
        self.period = period
        let calendar = Calendar.current
        let chosen = period.start.map { start in plays.filter { $0.date >= start } } ?? plays
        minutes = chosen.reduce(0) { $0 + $1.seconds } / 60
        songCount = Set(chosen.map(\.trackID)).count
        let artistKey: (PlayHistory.Play) -> String = { $0.artist.isEmpty ? "Unknown Artist" : $0.artist }
        artistCount = Set(chosen.map(artistKey)).count

        topSongs = Dictionary(grouping: chosen, by: \.trackID).map { id, plays in
            Song(id: id, title: plays[0].title, artist: plays[0].artist, image: plays.last?.image,
                 plays: plays.count, minutes: plays.reduce(0) { $0 + $1.seconds } / 60)
        }
        .sorted { ($0.plays, $0.minutes) > ($1.plays, $1.minutes) }
        .prefix(5).map { $0 }

        topArtists = Dictionary(grouping: chosen, by: artistKey)
            .filter { $0.key != "Unknown Artist" }
            .map { name, plays in
                // Their most played song's cover stands for them.
                let favourite = Dictionary(grouping: plays, by: \.trackID).max { $0.value.count < $1.value.count }
                return Artist(name: name, image: favourite?.value.last?.image,
                              minutes: plays.reduce(0) { $0 + $1.seconds } / 60, plays: plays.count)
            }
            .sorted { $0.minutes > $1.minutes }
            .prefix(5).map { $0 }

        var byHour = [Int](repeating: 0, count: 24)
        for play in chosen { byHour[calendar.component(.hour, from: play.date)] += play.seconds }
        hours = byHour.enumerated().map { hour, seconds in
            Bar(id: hour, label: String(hour), minutes: seconds / 60)
        }

        switch period {
        case .month:
            let days = calendar.range(of: .day, in: .month, for: .now)?.count ?? 31
            var byDay = [Int](repeating: 0, count: days)
            for play in chosen { byDay[calendar.component(.day, from: play.date) - 1] += play.seconds }
            timeline = byDay.enumerated().map { Bar(id: $0 + 1, label: String($0 + 1), minutes: $1 / 60) }
        case .year:
            var byMonth = [Int](repeating: 0, count: 12)
            for play in chosen { byMonth[calendar.component(.month, from: play.date) - 1] += play.seconds }
            let names = calendar.shortMonthSymbols
            timeline = byMonth.enumerated().map { Bar(id: $0, label: names[$0], minutes: $1 / 60) }
        case .all:
            let byYear = Dictionary(grouping: chosen) { calendar.component(.year, from: $0.date) }
            timeline = byYear.keys.sorted().map { year in
                Bar(id: year, label: String(year), minutes: byYear[year]!.reduce(0) { $0 + $1.seconds } / 60)
            }
        }
    }
}

/// "Your Stats" in the sidebar: top songs and artists, minutes listened and when.
struct StatsPage: View {
    @ObservedObject private var history = PlayHistory.shared
    @State private var period = ListeningSummary.Period.year

    var body: some View {
        let summary = ListeningSummary(history.plays, period: period)
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Your Stats").font(.system(size: 32, weight: .bold))
                    Spacer()
                    Picker("Period", selection: $period) {
                        ForEach(ListeningSummary.Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                    Button { ShareCenter.shared.share(summary) } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(summary.isEmpty)
                }

                if summary.isEmpty {
                    ContentUnavailableView("Nothing Here Yet", systemImage: "chart.bar",
                                           description: Text("Listen to some music, and your top songs, artists and listening time will show up here."))
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    hero(summary)
                    HStack(alignment: .top, spacing: 22) {
                        topSongs(summary).frame(maxWidth: .infinity, alignment: .topLeading)
                        topArtists(summary).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    HStack(alignment: .top, spacing: 22) {
                        chart("When You Listen", summary.hours, every: 3)
                        chart(period == .month ? "This Month" : period == .year ? "This Year" : "By Year",
                              summary.timeline, every: period == .month ? 5 : 1)
                    }
                }
            }
            .padding(28)
        }
    }

    private func hero(_ summary: ListeningSummary) -> some View {
        HStack(spacing: 28) {
            if let artist = summary.topArtists.first {
                Artwork(urlString: artist.image, cornerRadius: 16)
                    .frame(width: 150, height: 150)
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(summary.period.title.uppercased())
                    .font(.system(size: 12, weight: .bold)).opacity(0.8)
                Text("\(summary.minutes.formatted()) minutes")
                    .font(.system(size: 40, weight: .heavy))
                Text("\(summary.songCount.formatted()) songs · \(summary.artistCount.formatted()) artists"
                     + (summary.listenerType.isEmpty ? "" : " · \(summary.listenerType)"))
                    .font(.system(size: 15, weight: .medium)).opacity(0.9)
                if let artist = summary.topArtists.first {
                    Text("Top artist: \(artist.name)").font(.system(size: 15, weight: .semibold)).padding(.top, 4)
                }
            }
            .foregroundStyle(.white)
            Spacer(minLength: 0)
        }
        .padding(26)
        // A fixed dark card, the same whatever the app colour.
        .background(
            LinearGradient(colors: [Color(white: 0.22), Color(white: 0.08)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private func topSongs(_ summary: ListeningSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Top Songs").font(.system(size: 19, weight: .bold))
            ForEach(Array(summary.topSongs.enumerated()), id: \.element.id) { rank, song in
                Button { play(song) } label: {
                    HStack(spacing: 12) {
                        Text("\(rank + 1)").font(.system(size: 17, weight: .bold)).foregroundStyle(.secondary).frame(width: 22)
                        Artwork(urlString: song.image, cornerRadius: 5).frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(song.title).font(.system(size: 13, weight: .medium))
                            Text(song.artist).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(song.plays == 1 ? "1 play" : "\(song.plays) plays")
                            .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Play")
            }
        }
    }

    private func topArtists(_ summary: ListeningSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Top Artists").font(.system(size: 19, weight: .bold))
            ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { rank, artist in
                Button { Navigator.shared.open(.artist(artist.name)) } label: {
                    HStack(spacing: 12) {
                        Text("\(rank + 1)").font(.system(size: 17, weight: .bold)).foregroundStyle(.secondary).frame(width: 22)
                        Artwork(urlString: artist.image, cornerRadius: 21).frame(width: 42, height: 42)
                        Text(artist.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(artist.minutes) min").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Go to Artist")
            }
        }
    }

    private func chart(_ title: String, _ bars: [ListeningSummary.Bar], every: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 19, weight: .bold))
            Chart(bars) { bar in
                BarMark(x: .value("When", bar.label), y: .value("Minutes", bar.minutes))
                    .foregroundStyle(Color.musicAccent.gradient)
                    .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks(values: bars.enumerated().filter { $0.offset % every == 0 }.map(\.element.label))
            }
            .chartYAxisLabel("min")
            .frame(height: 170)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Plays a top song; it's found in history or likes, since the log keeps only its name.
    private func play(_ song: ListeningSummary.Song) {
        let known = history.entries.map(\.track) + LikedSongs.shared.tracks + DownloadManager.shared.tracks
        guard let track = known.first(where: { $0.id == song.id }) else { return }
        let list = summaryTracks(known)
        PlayerManager.shared.play(track, in: list.contains { $0.id == track.id } ? list : [track])
    }

    private func summaryTracks(_ known: [Track]) -> [Track] {
        let summary = ListeningSummary(history.plays, period: period)
        return summary.topSongs.compactMap { song in known.first { $0.id == song.id } }
    }
}
