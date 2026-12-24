import AppKit
import MediaPlayer
import Combine

/// Tells macOS what is playing, so Control Center, the lock screen, media keys
/// and apps such as Boring Notch can show and control it.
final class NowPlayingCenter {
    static let shared = NowPlayingCenter()

    private var artwork: MPMediaItemArtwork?
    private var artworkURL: String?

    private var cancellables: Set<AnyCancellable> = []
    /// What macOS was last told. It counts on from there by itself, so it only
    /// needs to hear about the position again after a jump.
    private var reported = (position: 0.0, date: Date())

    private init() {}

    func start() {
        let commands = MPRemoteCommandCenter.shared()
        let player = PlayerManager.shared
        commands.playCommand.addTarget { _ in player.resume(); return .success }
        commands.pauseCommand.addTarget { _ in player.pause(); return .success }
        commands.togglePlayPauseCommand.addTarget { _ in player.togglePlayPause(); return .success }
        commands.nextTrackCommand.addTarget { _ in player.next(); return .success }
        commands.previousTrackCommand.addTarget { _ in player.previous(); return .success }
        commands.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            player.seek(to: event.positionTime)
            return .success
        }

        Publishers.Merge4(
            player.$nowPlaying.removeDuplicates().map { _ in () },
            player.$isPlaying.removeDuplicates().map { _ in () },
            player.$currentTrack.removeDuplicates().map { _ in () },
            player.progress.$duration.removeDuplicates().map { _ in () }
        )
        // The Next button depends on these.
        .merge(with: player.$queue.map { _ in () }, player.$repeatMode.map { _ in () })
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.update(player) }
        .store(in: &cancellables)

        player.progress.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self else { return }
                let elapsed = player.isPlaying ? Date().timeIntervalSince(reported.date) : 0
                if abs(reported.position + elapsed - time) > 1 { update(player) }
            }
            .store(in: &cancellables)
    }

    private func update(_ player: PlayerManager) {
        let center = MPNowPlayingInfoCenter.default()
        guard !player.nowPlaying.isEmpty else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = player.hasNext

        let track = player.currentTrack
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: player.nowPlaying,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.progress.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? 1.0 : 0.0,
        ]
        if player.progress.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = player.progress.duration
        }
        if let track {
            info[MPMediaItemPropertyArtist] = track.displayArtist
            info[MPMediaItemPropertyAlbumTitle] = track.displayAlbum
        }
        if track?.image != artworkURL {
            artworkURL = track?.image
            artwork = nil
            loadArtwork(for: player)
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        reported = (player.progress.currentTime, Date())
        center.playbackState = player.isPlaying ? .playing : .paused
    }

    private func loadArtwork(for player: PlayerManager) {
        guard let address = artworkURL, let url = URL(string: address) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  address == artworkURL, let made = Self.makeArtwork(data) else { return }
            artwork = made
            update(player)
        }
    }

    // macOS asks for the picture on a background thread, so this must not be
    // tied to the main actor.
    private nonisolated static func makeArtwork(_ data: Data) -> MPMediaItemArtwork? {
        guard let image = NSImage(data: data) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in
            NSImage(data: data) ?? NSImage()
        }
    }
}
