import SwiftUI

enum RepeatMode: String {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }

    var label: String {
        switch self {
        case .off: "Repeat Off"
        case .all: "Repeat All"
        case .one: "Repeat One Song"
        }
    }
}

struct RepeatButton: View {
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        let mode = player.repeatMode
        Button { player.repeatMode = mode.next } label: {
            Image(systemName: mode == .one ? "repeat.1" : "repeat")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(mode == .off ? Color.secondary : .white)
                .frame(width: 32, height: 24)
                .background(mode == .off ? Color.primary.opacity(0.08) : .musicAccent, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(mode.label)
        .accessibilityLabel(mode.label)
    }
}

/// The songs that play next, beside the page. Drag to reorder, or drop songs in.
struct QueuePanel: View {
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Up Next").font(.system(size: 17, weight: .bold))
                Spacer()
                if !player.upNext.isEmpty {
                    Button("Clear") { player.clearUpNext() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.musicAccent)
                }
                SleepTimerButton()
                RepeatButton()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(player.upNext) { track in
                        QueueRow(track: track)
                            .modifier(SongDrop { player.placeInQueue($0, before: track) })
                    }
                    Group {
                        if player.upNext.isEmpty {
                            Text(message)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 24)
                                .frame(maxWidth: .infinity, minHeight: 200)
                        } else {
                            Color.clear.frame(height: 200)
                        }
                    }
                    .contentShape(Rectangle())
                    .modifier(SongDrop { player.placeInQueue($0, before: nil) })
                }
                .padding(.horizontal, 8)
            }
        }
        .font(.system(size: 13))
    }

    private var message: String {
        switch player.repeatMode {
        case .one where player.currentTrack != nil: "This song repeats."
        case .all where player.currentTrack != nil: "The list starts again after this song."
        default: "Nothing up next. Right-click a song and choose Play Next, or drag songs here."
        }
    }
}

private struct QueueRow: View {
    let track: Track
    @ObservedObject private var player = PlayerManager.shared
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button { player.play(track, in: player.queue) } label: {
                HStack(spacing: 10) {
                    Artwork(urlString: track.image, cornerRadius: 5).frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.displayName)
                        Text(track.displayArtist).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(track.displayName), \(track.displayArtist)")

            Button { player.removeFromQueue(track) } label: {
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Remove from Up Next")
            .accessibilityLabel("Remove \(track.displayName) from Up Next")
        }
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .draggable(track)
        .contextMenu {
            TrackMenu(track: track)
            Divider()
            Button("Remove from Up Next") { player.removeFromQueue(track) }
        }
    }
}
