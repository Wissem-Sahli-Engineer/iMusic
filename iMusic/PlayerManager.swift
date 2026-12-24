import Foundation
import AVFoundation
public import Combine

final class PlayerManager: ObservableObject {
    static let shared = PlayerManager()
    private var player: AVPlayer?
    @Published var nowPlaying: String = ""

    func play(urlString: String, title: String) {
        guard let url = URL(string: urlString) else { return }
        player = AVPlayer(url: url)
        player?.play()
        nowPlaying = title
    }
    func pause() { player?.pause() }
    func resume() { player?.play() }
}
