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

    private let player = AVPlayer()
    /// Used instead of AVPlayer for YouTube songs.
    let youtube = YouTubePlayer()
    private var cancellables: Set<AnyCancellable> = []
    private var timeObserver: Any?

    let progress = PlaybackProgress()

    @Published var nowPlaying: String = ""
    @Published private(set) var isPlaying = false
    /// The track being played, used for artwork and artist name.
    @Published private(set) var currentTrack: Track?
    @Published private(set) var queue: [Track] = []
    @Published var volume: Double = 1 {
        didSet {
            player.volume = Float(volume)
            youtube.setVolume(volume)
        }
    }

    /// What happens at the end of the list, or of the song.
    @Published var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode") }
    }

    private var isYouTube: Bool { currentTrack?.source == .youtube }

    private init() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, !self.isYouTube else { return }
                self.isPlaying = status != .paused
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                self.songEnded()
            }
            .store(in: &cancellables)

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isYouTube else { return }
                self.progress.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let length = self.player.currentItem?.duration.seconds, length.isFinite {
                    self.progress.duration = length
                }
            }
        }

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

    // MARK: Playing

    /// Plays a track and remembers the list it came from for previous / next.
    func play(_ track: Track, in tracks: [Track]) {
        currentTrack = track
        queue = tracks
        progress.currentTime = 0
        progress.duration = Double(track.duration ?? 0)
        nowPlaying = track.displayName

        if track.source == .youtube {
            player.replaceCurrentItem(with: nil)
            youtube.load(videoID: track.audio)
            youtube.setVolume(volume)
        } else if track.source == .deezer, DownloadManager.shared.localFile(for: track) == nil {
            // Deezer only has 30-second previews: play the full song from Zade when it has it.
            youtube.stop()
            player.pause()
            Task {
                let full = await DeezerService.fullVersionURL(of: track)
                // The person may have picked another song while this was looking.
                guard currentTrack?.id == track.id else { return }
                if full == nil { nowPlaying = "\(track.displayName) (Preview)" }
                guard let url = URL(string: full ?? track.audio) else { return }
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

    func pause() { isYouTube ? youtube.pause() : player.pause() }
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
        if repeatMode == .one {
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
