import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers

/// Opens the "Share as Picture" sheet for a song (optionally with a lyric) or for listening stats.
final class ShareCenter: ObservableObject {
    static let shared = ShareCenter()

    struct Request: Identifiable {
        enum Content {
            case song(Track, lyric: String?)
            case stats(ListeningSummary)
        }
        let id = UUID()
        let content: Content
    }

    @Published var request: Request?

    func share(_ track: Track, lyric: String? = nil) {
        request = Request(content: .song(track, lyric: lyric))
    }

    func share(_ summary: ListeningSummary) {
        request = Request(content: .stats(summary))
    }
}

/// How the picture is coloured.
enum ShareStyle: String, CaseIterable, Identifiable {
    case cover = "Cover", color = "App Color", classic = "Classic"
    var id: Self { self }
}

/// Builds a 1080 × 1350 picture (Instagram's portrait size) and offers to share, copy or save it.
struct ShareSheet: View {
    let request: ShareCenter.Request
    @Environment(\.dismiss) private var dismiss
    @State private var style = ShareStyle.cover
    @State private var lyric: String?
    @State private var cover: NSImage?
    @State private var rendered: NSImage?
    @ObservedObject private var store = LyricsStore.shared

    static let size = CGSize(width: 1080, height: 1350)

    var body: some View {
        VStack(spacing: 16) {
            Text(title).font(.system(size: 17, weight: .semibold))

            Group {
                if let rendered {
                    Image(nsImage: rendered).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .frame(width: 320, height: 400)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 4)

            Form {
                Picker("Style", selection: $style) {
                    ForEach(ShareStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if case .song = request.content, !lyricLines.isEmpty {
                    Picker("Lyric", selection: $lyric) {
                        Text("None").tag(String?.none)
                        ForEach(lyricLines, id: \.self) { Text($0).lineLimit(1).tag(Optional($0)) }
                    }
                }
            }
            .formStyle(.columns)
            .frame(width: 360)

            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Copy") { copy() }.disabled(rendered == nil)
                Button("Save…") { save() }.disabled(rendered == nil)
                if let rendered {
                    ShareLink(item: Image(nsImage: rendered), preview: SharePreview(title, image: Image(nsImage: rendered))) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(22)
        .frame(width: 420)
        .task {
            if case .song(_, let chosen) = request.content { lyric = chosen }
            cover = await loadCover()
            render()
        }
        .onChange(of: style) { render() }
        .onChange(of: lyric) { render() }
    }

    private var title: String {
        switch request.content {
        case .song(let track, _): "Share “\(track.displayName)”"
        case .stats(let summary): "Share Your \(summary.period.title)"
        }
    }

    /// Distinct lines of the song's lyrics, to pick one for the picture.
    private var lyricLines: [String] {
        guard case .song(let track, _) = request.content else { return [] }
        let lines: [String] = switch store.states[track.id] {
        case .synced(let lines): lines.map(\.text)
        case .plain(let text): text.components(separatedBy: .newlines)
        default: []
        }
        var seen = Set<String>()
        return lines.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private var coverURL: String? {
        switch request.content {
        case .song(let track, _): track.image
        case .stats(let summary): summary.topArtists.first?.image ?? summary.topSongs.first?.image
        }
    }

    /// ImageRenderer can't wait for AsyncImage, so the cover is loaded first.
    private func loadCover() async -> NSImage? {
        guard let link = coverURL, let url = URL(string: link) else { return nil }
        if url.isFileURL { return NSImage(contentsOf: url) }
        guard let data = try? await URLSession.shared.data(from: url).0 else { return nil }
        return NSImage(data: data)
    }

    private func render() {
        let card: AnyView = switch request.content {
        case .song(let track, _): AnyView(SongShareCard(track: track, lyric: lyric, cover: cover, style: style))
        case .stats(let summary): AnyView(StatsShareCard(summary: summary, cover: cover, style: style))
        }
        let renderer = ImageRenderer(content: card.frame(width: Self.size.width, height: Self.size.height))
        renderer.scale = 1
        rendered = renderer.nsImage
    }

    private func pngData() -> Data? {
        guard let rendered, let tiff = rendered.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    private func copy() {
        guard let rendered else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([rendered])
        NoticeCenter.shared.info("Picture copied", "Paste it into a message or post.", icon: "doc.on.doc")
    }

    private func save() {
        guard let data = pngData() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(title.replacingOccurrences(of: "Share ", with: "").replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: "")).png"
        panel.directoryURL = .downloadsDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
            NoticeCenter.shared.info("Picture saved", url.lastPathComponent, icon: "checkmark.circle")
        } catch {
            NoticeCenter.shared.info("Couldn’t save the picture", error.localizedDescription, icon: "exclamationmark.triangle")
        }
    }
}

// MARK: Cards

/// The background shared by both cards: the blurred cover, the app colour, or plain white.
private struct CardBackground: View {
    let cover: NSImage?
    let style: ShareStyle

    var body: some View {
        switch style {
        case .cover:
            ZStack {
                Color(white: 0.1)
                if let cover {
                    Image(nsImage: cover).resizable().scaledToFill().blur(radius: 80).opacity(0.85)
                }
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
            }
        case .color:
            LinearGradient(colors: [Color.musicAccent, Color.musicAccent.mix(with: .black, by: 0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        case .classic:
            Color.white
        }
    }
}

private struct CardCover: View {
    let cover: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let cover {
                Image(nsImage: cover).resizable().scaledToFill()
            } else {
                Rectangle().fill(.gray.opacity(0.3))
                    .overlay { Image(systemName: "music.note").font(.system(size: size / 4)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 30, y: 16)
    }
}

private struct Signature: View {
    let style: ShareStyle
    var body: some View {
        Label("iMusic", systemImage: "music.note")
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(style == .classic ? Color.black.opacity(0.5) : Color.white.opacity(0.75))
    }
}

struct SongShareCard: View {
    let track: Track
    let lyric: String?
    let cover: NSImage?
    let style: ShareStyle

    private var ink: Color { style == .classic ? .black : .white }

    var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                CardCover(cover: cover, size: lyric == nil ? 760 : 520)
                    .frame(maxWidth: .infinity, alignment: lyric == nil ? .center : .leading)
                if let lyric {
                    Text("“\(lyric)”")
                        .font(.system(size: 62, weight: .bold))
                        .foregroundStyle(ink)
                        .lineLimit(5)
                        .minimumScaleFactor(0.5)
                        .padding(.top, 60)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(track.displayName).font(.system(size: lyric == nil ? 64 : 44, weight: .heavy))
                    Text(track.displayArtist).font(.system(size: lyric == nil ? 44 : 34, weight: .medium)).opacity(0.75)
                }
                .foregroundStyle(ink)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .padding(.top, lyric == nil ? 64 : 36)
                Spacer(minLength: 0)
                Signature(style: style)
            }
            .padding(90)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // A background, so the oversized blurred cover can't push the layout sideways.
            .background { CardBackground(cover: cover, style: style) }
            .clipped()
    }
}

struct StatsShareCard: View {
    let summary: ListeningSummary
    let cover: NSImage?
    let style: ShareStyle

    private var ink: Color { style == .classic ? .black : .white }

    var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("MY \(summary.period.title.uppercased()) IN MUSIC")
                    .font(.system(size: 34, weight: .heavy)).opacity(0.8)
                Text("\(summary.minutes.formatted())")
                    .font(.system(size: 150, weight: .black))
                    .minimumScaleFactor(0.5).lineLimit(1)
                    .padding(.top, 20)
                Text("minutes listened").font(.system(size: 42, weight: .semibold)).opacity(0.85)

                HStack(alignment: .top, spacing: 60) {
                    column("Top Artists", summary.topArtists.prefix(5).map(\.name))
                    column("Top Songs", summary.topSongs.prefix(5).map(\.title))
                }
                .padding(.top, 70)

                Spacer(minLength: 0)
                HStack {
                    if !summary.listenerType.isEmpty {
                        Text(summary.listenerType).font(.system(size: 34, weight: .bold))
                    }
                    Spacer()
                    Signature(style: style)
                }
            }
            .foregroundStyle(ink)
            .padding(90)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background { CardBackground(cover: cover, style: style) }
            .clipped()
    }

    private func column(_ title: String, _ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title.uppercased()).font(.system(size: 26, weight: .heavy)).opacity(0.7)
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                Text("\(index + 1)  \(name)")
                    .font(.system(size: 38, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
