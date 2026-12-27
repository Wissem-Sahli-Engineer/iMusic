import SwiftUI
import AppKit

/// How much disk space My Music uses. On the same disk, macOS lets a copied song
/// share storage with the original file, so the real cost is often far below the size.
nonisolated struct MusicSpace: Equatable, Sendable {
    /// The size of all the songs.
    var total: Int64 = 0
    /// The part stored only for iMusic, which is what removing the songs would free.
    var extra: Int64 = 0

    var explanation: String {
        let shared = total - extra
        if shared * 20 < total {
            return "iMusic keeps its own copy of each song. Songs you remove from My Music go to the Trash, and emptying it frees their space."
        }
        if extra * 100 < total {
            return "These songs share storage with other copies on this Mac, such as your original files, so they take almost no extra space. If you delete those, iMusic’s copies keep the space."
        }
        return "Some of these songs share storage with other copies on this Mac, such as your original files. Only the extra space is used just for iMusic."
    }

    @concurrent
    static func measure(_ files: [URL]) async -> MusicSpace {
        files.reduce(into: MusicSpace()) { space, file in
            let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            space.total += size
            // Disk space comes in blocks, so a small file can take slightly more than its size.
            space.extra += min(unshared(file) ?? size, size)
        }
    }

    /// Bytes of a file that no other file shares, or nil if the disk can't tell.
    private static func unshared(_ file: URL) -> Int64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var answer = [UInt8](repeating: 0, count: 12) // a 4-byte length, then the 8-byte size
        guard getattrlist(file.path, &request, &answer, answer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        return answer.withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self) == 12 ? $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) : nil
        }
    }
}

/// Settings, shown inside the main window: from the sidebar's Settings button or Command-comma.
struct SettingsView: View {
    private enum Pane: String, CaseIterable, Identifiable {
        case general = "General", sound = "Sound", downloads = "Downloads", storage = "Storage"
        var id: Self { self }
    }

    @State private var pane = Pane.general

    var body: some View {
        // A centred column, like System Settings.
        VStack(spacing: 14) {
            Text("Settings")
                .font(.system(size: 32, weight: .bold))
            Picker("Section", selection: $pane) {
                ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)

            Group {
                switch pane {
                case .general: GeneralSettings()
                case .sound: SoundSettings()
                case .downloads: DownloadSettings()
                case .storage: StorageSettings()
                }
            }
        }
        .frame(maxWidth: 640)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Appearance, app colour and window size.
private struct GeneralSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(Appearance.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                footnote("Automatic follows your Mac: light during the day, dark at night if your Mac is set that way.")
            }

            Section {
                Toggle("Classic Covers", isOn: $settings.classicCovers)
            } footer: {
                footnote("Draws the covers of genres, Liked Songs, My Music, Downloads and icon playlists in black on white, like the iMusic icon. Each keeps its own picture. Song and album artwork stays in colour.")
            }

            Section {
                LabeledContent("App Color") {
                    HStack(spacing: 7) {
                        ForEach(AccentChoice.allCases) { choice in
                            ColorSwatch(choice: choice, isSelected: settings.accent == choice) {
                                settings.accent = choice
                            }
                        }
                    }
                }
            } footer: {
                footnote("Used for buttons, the song that is playing, hearts and other highlights. Now: \(settings.accent.name).")
            }

            Section {
                Picker("Window Size", selection: $settings.windowSize) {
                    ForEach(WindowSize.allCases) { Text($0.name).tag($0) }
                }
                .onChange(of: settings.windowSize) { settings.applyWindowSize() }
            } footer: {
                footnote(settings.windowSize.explanation + " You can still drag the window's edges to any size.")
            }

            UpdateSettings()
        }
        .formStyle(.grouped)
    }
}

/// A coloured circle like the accent colours in System Settings.
private struct ColorSwatch: View {
    let choice: AccentChoice
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(choice.color.gradient)
                .frame(width: 18, height: 18)
                .overlay { Circle().strokeBorder(.black.opacity(0.15)) }
                .overlay {
                    if isSelected { Circle().fill(.white).frame(width: 6, height: 6) }
                }
                .padding(3)
                .overlay { if isSelected { Circle().strokeBorder(choice.color, lineWidth: 2) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(choice.name)
        .accessibilityLabel(choice.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Equalizer presets, each with what it does to the sound.
private struct SoundSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        Form {
            Section {
                Toggle("Autoplay", isOn: $player.autoplay)
            } footer: {
                footnote("When the songs you picked run out, keep playing songs that sound like the last one. They appear in Up Next.")
            }
            Section {
                EQCurve(gains: settings.equalizer.gains, color: settings.accent.color)
                    .animation(.easeInOut(duration: 0.3), value: settings.equalizer)
            }
            Section {
                ForEach(EQPreset.allCases) { preset in
                    Button { settings.equalizer = preset } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: settings.equalizer == preset ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(settings.equalizer == preset ? settings.accent.color : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name).font(.system(size: 13, weight: .medium))
                                Text(preset.explanation).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(settings.equalizer == preset ? .isSelected : [])
                }
            } header: {
                Text("Equalizer")
            } footer: {
                footnote("An equalizer turns some sounds up and others down: bass (low notes like drums) on the left, treble (high notes like cymbals) on the right. Changes are heard right away. Songs playing in the YouTube video player aren't affected.")
            }
        }
        .formStyle(.grouped)
    }
}

/// Five bars showing how much each range is turned up (above the line) or down (below).
private struct EQCurve: View {
    let gains: [Float]
    let color: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 18) {
            ForEach(Array(gains.enumerated()), id: \.offset) { index, gain in
                VStack(spacing: 6) {
                    GeometryReader { box in
                        let middle = box.size.height / 2
                        let height = CGFloat(abs(gain)) / 8 * middle
                        RoundedRectangle(cornerRadius: 3)
                            .fill(color.gradient)
                            .frame(height: max(height, 2))
                            .offset(y: gain >= 0 ? middle - height : middle)
                        Rectangle().fill(.secondary.opacity(0.4)).frame(height: 1).offset(y: middle)
                    }
                    .frame(width: 34, height: 70)
                    Text(EQPreset.bandNames[index] + " Hz").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement()
        .accessibilityLabel("Equalizer curve")
    }
}

/// Download quality, each option with what it means for sound and space.
private struct DownloadSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach(AudioQuality.allCases) { quality in
                    Button { settings.quality = quality } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: settings.quality == quality ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(settings.quality == quality ? settings.accent.color : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(quality.name).font(.system(size: 13, weight: .medium))
                                Text(quality.explanation).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(settings.quality == quality ? .isSelected : [])
                }
            } header: {
                Text("Download Quality")
            } footer: {
                footnote("Applies to new downloads from Zade and Deezer. YouTube songs are saved in YouTube’s own quality, about 128 kbps. Songs you already downloaded keep their quality. Jamendo songs always download at their one available quality. Streaming always uses the best quality.")
            }
        }
        .formStyle(.grouped)
    }
}

/// How much space music takes on this Mac.
private struct StorageSettings: View {
    @ObservedObject private var music = MyMusic.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var space: MusicSpace?
    @State private var downloadedBytes: Int64?

    var body: some View {
        Form {
            Section {
                LabeledContent("Songs", value: downloads.tracks.count.formatted())
                LabeledContent("Space used", value: size(downloadedBytes))
                Button("Show in Finder") { downloads.openFolder() }
            } header: {
                Text("Downloads")
            } footer: {
                footnote("Downloads are kept in iMusic’s own folder, so clearing your Mac’s Downloads folder doesn’t delete them. Remove songs from the Downloads page. Lower the download quality to fit more songs.")
            }

            Section {
                LabeledContent("Songs", value: music.songs.count.formatted())
                LabeledContent("Size of songs", value: size(space?.total))
                LabeledContent("Extra space used on this Mac", value: size(space?.extra))
            } header: {
                Text("My Music")
            } footer: {
                if let space, space.total > 0 {
                    footnote(space.explanation)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: "\(music.songs.count)-\(downloads.tracks.count)") { await update() }
        // Deleting an original in Finder changes how much is shared.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await update() }
        }
    }

    private func size(_ bytes: Int64?) -> String {
        bytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…"
    }

    private func update() async {
        space = await MusicSpace.measure(music.tracks.compactMap(MyMusic.file))
        downloadedBytes = await MusicSpace.measure(downloads.tracks.compactMap(downloads.localFile)).total
    }
}

private func footnote(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
}
