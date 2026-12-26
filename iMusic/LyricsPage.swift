import SwiftUI
import Combine
import Translation
import NaturalLanguage

/// Whether the lyrics are open in the main window.
final class LyricsScreen: ObservableObject {
    static let shared = LyricsScreen()
    @Published var isOpen = false

    /// Plays the song, unless it is already the current one, and opens its lyrics.
    func open(_ track: Track, in tracks: [Track]) {
        let player = PlayerManager.shared
        if player.currentTrack?.id != track.id { player.play(track, in: tracks) }
        isOpen = true
    }
}

/// Cover on the left and lyrics on the right, over a blurred copy of the cover.
struct LyricsPage: View {
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        HStack(spacing: 44) {
            VStack(alignment: .leading, spacing: 14) {
                Artwork(urlString: player.currentTrack?.image, cornerRadius: 14)
                    .frame(maxWidth: 300)
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.nowPlaying).font(.system(size: 20, weight: .bold))
                        if let track = player.currentTrack {
                            PageLink.artist(track).font(.system(size: 15)).foregroundStyle(.secondary)
                            PageLink.album(track).font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(2)
                    Spacer(minLength: 8)
                    if let track = player.currentTrack {
                        HStack(spacing: 4) {
                            LikeButton(track: track)
                            if track.source != .file, DownloadManager.canDownload(track) { DownloadButton(track: track) }
                        }
                    }
                }
                .frame(maxWidth: 300)
            }
            .frame(width: 260)

            FullLyrics(track: player.currentTrack, progress: player.progress)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 10) {
            if let track = player.currentTrack {
                CircleButton(icon: "square.and.arrow.up", label: "Share as Picture") {
                    ShareCenter.shared.share(track, lyric: currentLyric)
                }
            }
            if let track = player.currentTrack {
                CircleButton(icon: "dot.radiowaves.left.and.right",
                             label: player.isRadio ? "Radio is on" : "Start Radio: keep playing songs like this one",
                             isOn: player.isRadio) {
                    if !player.isRadio { player.startRadio(from: track) }
                }
            }
            KaraokeButton()
            if #available(macOS 15, *) { TranslateButton() }
            Button { LyricsScreen.shared.isOpen = false } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.15), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close Lyrics")
            .accessibilityLabel("Close Lyrics")
            }
            .padding(16)
        }
        .environment(\.colorScheme, .dark)
    }

    /// The line being sung, to start the share picture with.
    private var currentLyric: String? {
        guard let track = player.currentTrack,
              case .synced(let lines) = LyricsStore.shared.states[track.id] else { return nil }
        let text = lines.last { $0.time <= player.progress.currentTime + 0.3 }?.text ?? ""
        return text.isEmpty ? nil : text
    }

    private var backdrop: some View {
        ZStack {
            Color(white: 0.12)
            AsyncImage(url: player.currentTrack?.image.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: { Color.clear }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .blur(radius: 70, opaque: true)
            .opacity(0.7)
            Color.black.opacity(0.45)
        }
        .clipped()
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Every line of the song. Timed lyrics follow the music; click a line to jump to it.
struct FullLyrics: View {
    let track: Track?
    @ObservedObject var progress: PlaybackProgress
    @ObservedObject private var store = LyricsStore.shared
    @ObservedObject private var translator = LyricsTranslator.shared
    @ObservedObject private var connection = Connectivity.shared
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage("translateLyrics") private var translates = false
    @AppStorage("lyricsLanguage") private var language = ""

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { translationNote }
            // Again when back online, in case they failed while offline.
            .task(id: "\(track?.id ?? "")|\(connection.reconnects)") {
                if let track { await store.load(track) }
            }
            .translatesLyrics(of: track)
    }

    private var key: String? { track.map { LyricsTranslator.key($0, language) } }

    private var lines: [String]? { track.flatMap { LyricsTranslator.lines(of: $0) } }

    /// Translated lines, when translation is on and ready.
    private var translated: [String?]? {
        guard translates, let key, case .done(let lines) = translator.results[key] else { return nil }
        return lines
    }

    @ViewBuilder private var translationNote: some View {
        if translates, let key, lines != nil {
            Group {
                switch translator.results[key] {
                case .working: Label("Translating…", systemImage: "translate")
                case .sameLanguage: Label("Already in \(LyricsTranslator.name(of: language))", systemImage: "translate")
                case .failed:
                    Button { translator.retry(key) } label: {
                        Label("Couldn’t translate. Try Again", systemImage: "exclamationmark.triangle")
                    }
                    .buttonStyle(.plain)
                default: EmptyView()
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.white.opacity(0.1), in: Capsule())
            .padding(.top, 14)
        }
    }

    @ViewBuilder private var content: some View {
        if let track {
            switch store.states[track.id] {
            case .synced(let lines): timed(lines).id(track.id)
            case .plain(let text):
                ScrollView {
                    if let translated {
                        // Each line followed by its translation.
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(Array(text.components(separatedBy: .newlines).enumerated()), id: \.offset) { index, line in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(line).font(.system(size: 20, weight: .semibold))
                                    if index < translated.count, let words = translated[index] {
                                        Text(words).font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 50)
                    } else {
                        Text(text)
                            .font(.system(size: 20, weight: .semibold))
                            .lineSpacing(9)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 50)
                    }
                }
                .scrollIndicators(.never)
                .id(track.id)
            case .instrumental: message("This song is instrumental", "pianokeys")
            case .notFound:
                message(track.source == .youtube ? "No lyrics found for this YouTube version" : "No lyrics found for this song",
                        "quote.bubble")
            case .failed:
                VStack(spacing: 12) {
                    if connection.isOnline {
                        message("Couldn’t load the lyrics", "exclamationmark.icloud")
                        Button("Try Again") { Task { await store.load(track) } }
                    } else {
                        message("You’re offline", "wifi.slash")
                        Text("The lyrics will load when you’re back online. Downloaded songs keep theirs offline.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: 320)
                    }
                }
            case .loading, nil: ProgressView()
            }
        } else {
            message("Play a song to see its lyrics", "quote.bubble")
        }
    }

    private func timed(_ lines: [LyricsStore.Line]) -> some View {
        let current = lines.last { $0.time <= progress.currentTime + 0.3 }?.id
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        Button { PlayerManager.shared.seek(to: line.time) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                if settings.karaoke, line.id == current, !line.text.isEmpty {
                                    // Karaoke: the words light up as they're sung.
                                    KaraokeLine(line: line, next: index + 1 < lines.count ? lines[index + 1].time : nil)
                                } else {
                                    Text(line.text.isEmpty ? "♪" : line.text)
                                        .font(.system(size: 28, weight: .bold))
                                }
                                if let words = translation(of: line, in: lines) {
                                    Text(words).font(.system(size: 19, weight: .semibold)).opacity(0.75)
                                }
                            }
                            .foregroundStyle(Color.white.opacity(line.id == current ? 1 : 0.35))
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                        .contextMenu {
                            if let track, !line.text.isEmpty {
                                Button("Share This Lyric…") { ShareCenter.shared.share(track, lyric: line.text) }
                            }
                        }
                    }
                }
                .padding(.vertical, 220)
            }
            .scrollIndicators(.never)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                       .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .onChange(of: current, initial: true) {
                withAnimation(.easeInOut(duration: 0.4)) {
                    proxy.scrollTo(current ?? lines.first?.id, anchor: .center)
                }
            }
        }
    }

    private func translation(of line: LyricsStore.Line, in lines: [LyricsStore.Line]) -> String? {
        guard let translated, let index = lines.firstIndex(where: { $0.id == line.id }),
              index < translated.count else { return nil }
        return translated[index]
    }

    private func message(_ text: String, _ icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 34))
            Text(text).font(.system(size: 16, weight: .medium))
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: Translation

/// Translated lyrics, made on this Mac with Apple's Translation framework.
/// Keyed by song and language; each list lines up with the song's lines.
final class LyricsTranslator: ObservableObject {
    static let shared = LyricsTranslator()

    enum Result {
        case working
        case done([String?])
        /// The lyrics are already in the language picked.
        case sameLanguage
        case failed
    }

    @Published private(set) var results: [String: Result] = [:]

    /// Languages offered in the Translate menu; "" is the Mac's own language.
    static let languages = ["", "en", "fr", "ar", "es", "de", "it", "pt", "tr", "nl", "ru", "ja", "ko", "zh-Hans"]

    static func target(_ code: String) -> Locale.Language {
        code.isEmpty ? Locale.current.language : Locale.Language(identifier: code)
    }

    static func name(of code: String) -> String {
        let language = target(code)
        let name = Locale.current.localizedString(forIdentifier: language.maximalIdentifier)
            ?? Locale.current.localizedString(forLanguageCode: language.languageCode?.identifier ?? code) ?? code
        return code.isEmpty ? "\(name) (Mac Language)" : name
    }

    static func key(_ track: Track, _ code: String) -> String { "\(track.id)|\(code)" }

    /// The language most of the lyrics are written in, or nil if unclear.
    nonisolated static func language(of lines: [String]) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(lines.joined(separator: "\n"))
        guard let found = recognizer.dominantLanguage, found != .undetermined else { return nil }
        return Locale.Language(identifier: found.rawValue)
    }

    /// The song's lines, timed or plain, in order, once its lyrics are loaded.
    static func lines(of track: Track) -> [String]? {
        switch LyricsStore.shared.states[track.id] {
        case .synced(let lines): return lines.map(\.text)
        case .plain(let text): return text.components(separatedBy: .newlines)
        default: return nil
        }
    }

    /// The translation of the line at this index, when translation is on and ready.
    func line(_ index: Int, of track: Track) -> String? {
        guard UserDefaults.standard.bool(forKey: "translateLyrics"),
              case .done(let lines) = results[Self.key(track, UserDefaults.standard.string(forKey: "lyricsLanguage") ?? "")],
              lines.indices.contains(index) else { return nil }
        return lines[index]
    }

    /// Forgets a failed translation so it's tried again.
    func retry(_ key: String) { results[key] = nil }

    func needsWork(_ key: String) -> Bool {
        results[key] == nil
    }

    func begin(_ key: String) { results[key] = .working }
    func finish(_ key: String, _ result: Result) { results[key] = result }

    /// Translates every non-empty line in one batch, so the framework sees the whole song.
    @available(macOS 15, *)
    func translate(_ lines: [String], key: String, source: Locale.Language?, target: Locale.Language,
                   using session: TranslationSession) async {
        if let source, source.languageCode == target.languageCode {
            results[key] = .sameLanguage
            return
        }
        let wanted = lines.enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).isEmpty }
        let requests = wanted.map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        do {
            let responses = try await session.translations(from: requests)
            var translated = [String?](repeating: nil, count: lines.count)
            for (request, response) in zip(wanted, responses)
            where response.targetText.caseInsensitiveCompare(request.element) != .orderedSame {
                translated[request.offset] = response.targetText
            }
            results[key] = translated.allSatisfy { $0 == nil } ? .sameLanguage : .done(translated)
        } catch is CancellationError {
            // The view that started it closed; another one showing these lyrics will start again.
            results[key] = nil
        } catch {
            results[key] = Task.isCancelled ? nil : .failed
        }
    }
}

/// Turns translation on or off, and picks the language.
struct TranslateButton: View {
    @AppStorage("translateLyrics") private var isOn = false
    @AppStorage("lyricsLanguage") private var language = ""

    var body: some View {
        Menu {
            Toggle("Show Translation", isOn: $isOn)
            Divider()
            Picker("Translate Into", selection: $language) {
                ForEach(LyricsTranslator.languages, id: \.self) { Text(LyricsTranslator.name(of: $0)).tag($0) }
            }
            .pickerStyle(.inline)
            .onChange(of: language) { isOn = true }
        } label: {
            Image(systemName: "translate")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn ? Color.musicAccent : .primary)
                .frame(width: 30, height: 30)
                .background(.white.opacity(isOn ? 0.25 : 0.15), in: Circle())
                .contentShape(Circle())
        } primaryAction: {
            isOn.toggle()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(isOn ? "Hide Translation (click and hold to pick a language)" : "Translate Lyrics (click and hold to pick a language)")
        .accessibilityLabel(isOn ? "Hide translation" : "Translate lyrics")
    }
}

/// Translates the lyrics of a song whenever a view showing them is on screen, with translation on.
/// Used by the lyrics page and the mini player; whichever starts first does the work for both.
@available(macOS 15, *)
struct LyricsTranslationRunner: ViewModifier {
    let track: Track?
    @ObservedObject private var store = LyricsStore.shared
    @ObservedObject private var translator = LyricsTranslator.shared
    @AppStorage("translateLyrics") private var translates = false
    @AppStorage("lyricsLanguage") private var language = ""
    @State private var setup: TranslationSession.Configuration?
    /// What the running translation is for: its key, lines and detected language.
    @State private var pending: (key: String, lines: [String], source: Locale.Language?)?

    private var key: String? { track.map { LyricsTranslator.key($0, language) } }
    private var lines: [String]? { track.flatMap { LyricsTranslator.lines(of: $0) } }

    /// Changes when the song, its lyrics, the language or the switch change,
    /// or when an earlier attempt was dropped.
    private var runID: String {
        let waiting = key.map { translator.needsWork($0) } ?? false
        return "\(translates)|\(key ?? "")|\(lines?.count ?? -1)|\(waiting)"
    }

    func body(content: Content) -> some View {
        content
            .task(id: runID) { start() }
            .translationTask(setup) { session in
                guard let pending else { return }
                await translator.translate(pending.lines, key: pending.key, source: pending.source,
                                           target: LyricsTranslator.target(language), using: session)
            }
    }

    private func start() {
        guard translates, let key, let lines, translator.needsWork(key) else { return }
        let source = LyricsTranslator.language(of: lines)
        let target = LyricsTranslator.target(language)
        if let source, source.languageCode == target.languageCode {
            translator.finish(key, .sameLanguage)
            return
        }
        translator.begin(key)
        pending = (key, lines, source)
        let configuration = TranslationSession.Configuration(source: source, target: target)
        if setup == configuration { setup?.invalidate() } else { setup = configuration }
    }
}

/// A round button like the lyrics page's close button.
struct CircleButton: View {
    let icon: String
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn ? Color.musicAccent : .primary)
                .frame(width: 30, height: 30)
                .background(.white.opacity(isOn ? 0.25 : 0.15), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Turns karaoke on and off.
struct KaraokeButton: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        CircleButton(icon: settings.karaoke ? "music.mic.circle.fill" : "music.mic", label: settings.karaoke
                     ? "Turn Off Karaoke"
                     : "Karaoke: turn the singer down and light up the words as they’re sung",
                     isOn: settings.karaoke) {
            settings.karaoke.toggle()
            if settings.karaoke {
                NoticeCenter.shared.info("Karaoke on", player.isYouTube
                    ? "The words light up as they’re sung. The voice can’t be lowered in the YouTube video player."
                    : "The voice is turned down and the words light up as they’re sung. Works best with studio recordings.",
                    icon: "music.mic")
            }
        }
    }
}

/// One line of lyrics where the words light up in time. Lyrics only give the time each line
/// starts, so the words are spread over the line by their length, at a natural singing speed.
struct KaraokeLine: View {
    let line: LyricsStore.Line
    /// When the next line starts.
    let next: Double?

    private var words: [Substring] { line.text.split(separator: " ") }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            Text(styled(lit: litCharacters(at: PlayerManager.shared.exactTime)))
                .font(.system(size: 28, weight: .bold))
        }
    }

    /// Fully sung words are bright; the word being sung brightens as it goes.
    private func styled(lit: Double) -> AttributedString {
        var result = AttributedString()
        var used = 0
        for (index, word) in words.enumerated() {
            if index > 0 { result += AttributedString(" ") }
            let amount = min(max((lit - Double(used)) / Double(word.count), 0), 1)
            var piece = AttributedString(String(word))
            piece.foregroundColor = Color.white.opacity(0.35 + 0.65 * amount)
            result += piece
            used += word.count + 1
        }
        return result
    }

    /// How many characters have been sung, by now.
    private func litCharacters(at time: Double) -> Double {
        let total = Double(line.text.count)
        // About 13 characters a second, but always done before the next line starts.
        var length = max(total / 13, 0.8)
        if let next { length = min(length, max(next - line.time - 0.15, 0.3)) }
        return min(max((time - line.time) / length, 0), 1) * total
    }
}

/// Starts a radio from the song playing; lit while a radio plays.
struct RadioButton: View {
    var size: CGFloat = 13
    @ObservedObject private var player = PlayerManager.shared

    var body: some View {
        Button {
            if let track = player.currentTrack, !player.isRadio { player.startRadio(from: track) }
        } label: {
            Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: size))
                .foregroundStyle(player.isRadio ? Color.musicAccent : .secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(player.currentTrack == nil || player.isPreview)
        .help(player.isRadio ? "Radio is on: similar songs keep coming" : "Start Radio: keep playing songs like this one")
        .accessibilityLabel(player.isRadio ? "Radio is on" : "Start Radio")
    }
}
