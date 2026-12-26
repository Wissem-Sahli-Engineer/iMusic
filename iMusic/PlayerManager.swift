import Foundation
import AVFoundation
public import Combine

/// Position of the current song. Kept apart from PlayerManager so that only
/// the now-playing bar redraws while a song plays.
final class PlaybackProgress: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
}

final class PlayerManager: ObservableObject {
    static let shared = PlayerManager()

    /// Replaced by a new one at each crossfade, while the old one fades out.
    private var player = AVPlayer()
    /// Used instead of AVPlayer for YouTube songs.
    let youtube = YouTubePlayer()
    private var cancellables: Set<AnyCancellable> = []
    private var timeObserver: Any?

    let progress = PlaybackProgress()

    @Published var nowPlaying: String = ""
    @Published private(set) var isPlaying = false
    /// True while a YouTube fallback preview plays (see play(urlString:title:isPreview:)).
    @Published private(set) var isPreview = false
    /// The track being played, used for artwork and artist name.
    @Published private(set) var currentTrack: Track?
    @Published private(set) var queue: [Track] = []
    @Published var volume: Double = 1 {
        didSet {
            if outgoing == nil { player.volume = Float(volume) } // otherwise the fade sets it
            youtube.setVolume(volume)
        }
    }

    /// What happens at the end of the list, or of the song.
    @Published var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode") }
    }

    /// Seconds that one song overlaps the next; 0 is off.
    @Published var crossfade = UserDefaults.standard.integer(forKey: "crossfade") {
        didSet { UserDefaults.standard.set(crossfade, forKey: "crossfade") }
    }
    /// The song that is fading out.
    private var outgoing: AVPlayer?
    private var fadeTimer: Timer?
    private var statusObserver: AnyCancellable?

    /// True while the YouTube video player is in use. Downloaded YouTube songs play from their file instead.
    var isYouTube: Bool {
        guard !isPreview, let currentTrack, currentTrack.source == .youtube else { return false }
        return DownloadManager.shared.localFile(for: currentTrack) == nil
    }

    private init() {
        observePlayer()

        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                self.songEnded()
            }
            .store(in: &cancellables)

        youtube.onUpdate = { [weak self] time, duration, playing in
            guard let self, self.isYouTube else { return }
            self.progress.currentTime = time
            if duration > 0 { self.progress.duration = duration }
            self.isPlaying = playing
        }
        youtube.onEnded = { [weak self] in
            guard let self, self.isYouTube else { return }
            self.songEnded()
        }
    }

    /// Follows the state and position of the current player.
    private func observePlayer() {
        let player = player
        statusObserver = player.publisher(for: \.timeControlStatus)
            .dropFirst() // the state before anything has happened
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, !self.isYouTube else { return }
                self.isPlaying = status != .paused
            }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self, weak player] time in
            MainActor.assumeIsolated {
                guard let self, player === self.player, !self.isYouTube else { return }
                self.progress.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let length = self.player.currentItem?.duration.seconds, length.isFinite {
                    self.progress.duration = length
                    self.crossfadeIfDue(at: time.seconds, of: length)
                }
            }
        }
    }

    // MARK: Crossfade

    private func crossfadeIfDue(at time: Double, of length: Double) {
        let overlap = Double(crossfade)
        guard overlap > 0, length > overlap * 2, time >= length - overlap, isPlaying, outgoing == nil,
              repeatMode != .one, SleepTimer.shared.mode != .endOfSong,
              let index, hasNext, queue[(index + 1) % queue.count].source != .youtube else { return }
        let old = player
        if let timeObserver { old.removeTimeObserver(timeObserver) }
        player = AVPlayer()
        player.volume = 0
        observePlayer()
        next()

        outgoing = old
        let start = Date()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let outgoing = self.outgoing else { return }
                // The new song fades in as it plays, so slow loading does not cut its start.
                let out = min(Date().timeIntervalSince(start) / overlap, 1)
                let into = min(max(self.player.currentTime().seconds, 0) / overlap, 1)
                outgoing.volume = Float(self.volume * cos(out * .pi / 2))
                self.player.volume = Float(self.volume * sin((into.isFinite ? into : 0) * .pi / 2))
                if out == 1, into == 1 { self.endCrossfade() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    /// Finishes a crossfade at once, for example when another song is picked.
    private func endCrossfade() {
        guard outgoing != nil else { return }
        fadeTimer?.invalidate()
        fadeTimer = nil
        outgoing?.pause()
        outgoing = nil
        player.volume = Float(volume)
    }

    /// Used by the sleep timer.
    func fadeOutAndPause() {
        endCrossfade()
        Task {
            for step in 1...20 where isPlaying {
                let level = volume * (1 - Double(step) / 20)
                player.volume = Float(level)
                youtube.setVolume(level)
                try? await Task.sleep(for: .milliseconds(200))
            }
            pause()
            player.volume = Float(volume)
            youtube.setVolume(volume)
        }
    }

    // MARK: Playing

    /// Plays a track and remembers the list it came from for previous / next.
    func play(_ track: Track, in tracks: [Track]) {
        endCrossfade()
        isPreview = false
        currentTrack = track
        queue = tracks
        progress.currentTime = 0
        progress.duration = Double(track.duration ?? 0)
        nowPlaying = track.displayName

        if track.source == .youtube, DownloadManager.shared.localFile(for: track) == nil {
            player.replaceCurrentItem(with: nil)
            youtube.load(videoID: track.audio)
            youtube.setVolume(volume)
        } else if track.source == .deezer, DownloadManager.shared.localFile(for: track) == nil {
            // Deezer only has 30-second previews: play the full song from Zade when it has it.
            youtube.stop()
            player.pause()
            Task {
                var full = await DeezerService.fullVersionURL(of: track).flatMap(URL.init(string:))
                // Not on Zade: fetch the song's YouTube upload with yt-dlp (takes a few seconds).
                if full == nil, currentTrack?.id == track.id {
                    nowPlaying = "\(track.displayName) (Loading…)"
                    if let video = await DeezerService.youtubeVersion(of: track) {
                        full = try? await YouTubeService.previewFile(for: video.id)
                    }
                }
                // The person may have picked another song while this was looking.
                guard currentTrack?.id == track.id else { return }
                nowPlaying = full == nil ? "\(track.displayName) (Preview)" : track.displayName
                guard let url = full ?? URL(string: track.audio) else { return }
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
                player.play()
            }
        } else {
            youtube.stop()
            // Downloaded songs play from the saved file, so they work offline.
            guard let url = MyMusic.file(for: track) ?? DownloadManager.shared.localFile(for: track) ?? URL(string: track.audio) else { return }
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            player.play()
        }
    }

    /// Plays a bare stream link that isn't a song in a list, such as a YouTube fallback preview.
    /// `track` describes what is playing, for lyrics, artwork and the artist name.
    func play(urlString: String, title: String, isPreview: Bool = false, track: Track? = nil) {
        guard let url = URL(string: urlString) else { return }
        endCrossfade()
        youtube.stop()
        // Set first: isYouTube reads it, and a preview always plays its file, not the video player.
        self.isPreview = isPreview
        currentTrack = track
        queue = []
        progress.currentTime = 0
        progress.duration = Double(track?.duration ?? 0)
        nowPlaying = isPreview ? "\(title) (Preview)" : title
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.play()
    }

    /// Stops playback completely and clears the now-playing song.
    func stop() {
        endCrossfade()
        youtube.stop()
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentTrack = nil
        isPreview = false
        isPlaying = false
        progress.currentTime = 0
        progress.duration = 0
        nowPlaying = ""
    }

    func pause() {
        endCrossfade()
        isYouTube ? youtube.pause() : player.pause()
    }
    func resume() { isYouTube ? youtube.play() : player.play() }

    func togglePlayPause() {
        guard !nowPlaying.isEmpty else { return }
        if isPlaying {
            pause()
        } else {
            // Start again if the song already finished.
            if progress.duration > 0, progress.currentTime >= progress.duration - 0.5 { seek(to: 0) }
            resume()
        }
    }

    func seek(to seconds: Double) {
        endCrossfade()
        progress.currentTime = seconds
        if isYouTube {
            youtube.seek(to: seconds)
        } else {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        }
    }

    // MARK: Previous / next

    private var index: Int? { queue.firstIndex { $0.id == currentTrack?.id } }

    var hasNext: Bool {
        guard let index else { return false }
        return index + 1 < queue.count || repeatMode == .all
    }

    func next() {
        guard hasNext, let index else { return }
        play(queue[(index + 1) % queue.count], in: queue)
    }

    private func songEnded() {
        if SleepTimer.shared.mode == .endOfSong {
            SleepTimer.shared.cancel()
            pause()
        } else if repeatMode == .one {
            seek(to: 0)
            resume()
        } else if hasNext {
            next()
        }
    }

    /// Restarts the song, or goes back one if it has only just started.
    func previous() {
        if progress.currentTime < 3, let index, index > 0 {
            play(queue[index - 1], in: queue)
        } else {
            seek(to: 0)
        }
    }

    // MARK: Up Next

    var upNext: [Track] { index.map { Array(queue[($0 + 1)...]) } ?? [] }

    func playNext(_ track: Track) { placeInQueue(track, before: upNext.first { $0.id != track.id }) }
    func playLast(_ track: Track) { placeInQueue(track, before: nil) }

    /// Puts a song before another one that is up next, or last.
    /// With nothing loaded, it starts playing.
    func placeInQueue(_ track: Track, before target: Track?) {
        guard let currentTrack else { return play(track, in: [track]) }
        guard track.id != currentTrack.id else { return }
        queue.place(track, before: target)
    }

    func removeFromQueue(_ track: Track) {
        guard track.id != currentTrack?.id else { return }
        queue.removeAll { $0.id == track.id }
    }

    func clearUpNext() {
        if let index { queue.removeSubrange((index + 1)...) }
    }
}
