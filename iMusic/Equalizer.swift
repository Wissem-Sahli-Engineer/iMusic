import AVFoundation
import MediaToolbox
import os

/// Ready-made sound settings: how much each of five frequency ranges is turned up or down.
enum EQPreset: String, CaseIterable, Identifiable {
    case flat, bassBoost, trebleBoost, vocal, rock, pop, electronic, acoustic, lateNight

    var id: Self { self }

    var name: String {
        switch self {
        case .flat: "Off"
        case .bassBoost: "Bass Boost"
        case .trebleBoost: "Treble Boost"
        case .vocal: "Vocal"
        case .rock: "Rock"
        case .pop: "Pop"
        case .electronic: "Electronic"
        case .acoustic: "Acoustic"
        case .lateNight: "Late Night"
        }
    }

    var explanation: String {
        switch self {
        case .flat: "The song exactly as it was recorded."
        case .bassBoost: "Deeper, stronger bass and kick drums. Great for hip hop and small speakers."
        case .trebleBoost: "Brighter and crisper: cymbals, guitars and detail stand out."
        case .vocal: "Brings voices forward, so words and lyrics are clearer."
        case .rock: "Punchy drums and bright guitars, with the middle pulled back a little."
        case .pop: "Clear vocals with a light lift in bass and sparkle."
        case .electronic: "Strong sub bass and bright highs for dance and electronic music."
        case .acoustic: "Warm and natural, for guitars, pianos and unplugged songs."
        case .lateNight: "Softens bass and harsh highs, for quiet listening without losing the words."
        }
    }

    /// Decibels for 60 Hz, 250 Hz, 1 kHz, 4 kHz and 12 kHz.
    var gains: [Float] {
        switch self {
        case .flat: [0, 0, 0, 0, 0]
        case .bassBoost: [6, 3.5, 0, 0, 0]
        case .trebleBoost: [0, 0, 0, 3, 5.5]
        case .vocal: [-2, -1, 3, 3.5, 1]
        case .rock: [4, 1.5, -1.5, 2.5, 4]
        case .pop: [1.5, 0.5, 2, 1.5, 2]
        case .electronic: [5, 2, -1, 1.5, 4]
        case .acoustic: [2, 1.5, 0.5, 2, 2.5]
        case .lateNight: [-3, -1, 1.5, 1, -2.5]
        }
    }

    static let bandNames = ["60", "250", "1K", "4K", "12K"]
}

/// The preset in use, shared with the audio thread.
nonisolated final class EqualizerState: @unchecked Sendable {
    static let shared = EqualizerState()
    private let lock = OSAllocatedUnfairLock(initialState: (gains: [Float](repeating: 0, count: 5), version: 0))

    var current: (gains: [Float], version: Int) { lock.withLock { $0 } }

    func set(_ gains: [Float]) {
        lock.withLock { $0 = (gains, $0.version + 1) }
    }
}

/// Adds the equalizer to songs played with AVPlayer. Runs on the audio thread, so nothing here
/// touches the main actor. YouTube songs played in the web player aren't affected.
nonisolated enum Equalizer {
    static let frequencies: [Double] = [60, 250, 1000, 4000, 12000]

    /// Attaches the equalizer to an item. Safe to call while it already plays.
    static func attach(to item: AVPlayerItem) async {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
              let tap = makeTap() else { return }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        await MainActor.run { item.audioMix = mix }
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: nil,
            init: { _, _, storage in
                storage.pointee = Unmanaged.passRetained(TapContext()).toOpaque()
            },
            finalize: { tap in
                Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                context.prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, flags, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                context.process(buffers, frames: Int(framesOut.pointee))
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return status == noErr ? tap : nil
    }
}

/// One peaking or shelving filter (from the RBJ audio EQ cookbook), with its memory per channel.
nonisolated private struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: [Float], z2: [Float]

    init(channels: Int) {
        z1 = Array(repeating: 0, count: channels)
        z2 = Array(repeating: 0, count: channels)
    }

    enum Kind { case lowShelf, peak, highShelf }

    mutating func set(_ kind: Kind, frequency: Double, gain: Float, sampleRate: Double) {
        let a = pow(10, Double(gain) / 40)
        let w = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
        let cosW = cos(w), sinW = sin(w)
        var (nb0, nb1, nb2, na0, na1, na2): (Double, Double, Double, Double, Double, Double)
        switch kind {
        case .peak:
            let alpha = sinW / (2 * 1.0) // Q of 1: about an octave and a half wide
            (nb0, nb1, nb2) = (1 + alpha * a, -2 * cosW, 1 - alpha * a)
            (na0, na1, na2) = (1 + alpha / a, -2 * cosW, 1 - alpha / a)
        case .lowShelf, .highShelf:
            let alpha = sinW / 2 * sqrt(2) // shelf slope of 1
            let root = 2 * sqrt(a) * alpha
            let sign: Double = kind == .lowShelf ? 1 : -1
            nb0 = a * ((a + 1) - sign * (a - 1) * cosW + root)
            nb1 = sign * 2 * a * ((a - 1) - sign * (a + 1) * cosW)
            nb2 = a * ((a + 1) - sign * (a - 1) * cosW - root)
            na0 = (a + 1) + sign * (a - 1) * cosW + root
            na1 = -sign * 2 * ((a - 1) + sign * (a + 1) * cosW)
            na2 = (a + 1) + sign * (a - 1) * cosW - root
        }
        b0 = Float(nb0 / na0); b1 = Float(nb1 / na0); b2 = Float(nb2 / na0)
        a1 = Float(na1 / na0); a2 = Float(na2 / na0)
    }

    /// Transposed direct form II.
    @inline(__always) mutating func run(_ x: Float, channel c: Int) -> Float {
        let y = b0 * x + z1[c]
        z1[c] = b1 * x - a1 * y + z2[c]
        z2[c] = b2 * x - a2 * y
        return y
    }
}

/// The equalizer of one playing song.
nonisolated private final class TapContext {
    private var sampleRate = 44_100.0
    private var channels = 2
    private var interleaved = false
    private var isFloat = true
    private var filters: [Biquad] = []
    private var version = -1
    private var isFlat = true
    /// Turned down before boosting, so loud songs don't distort.
    private var preamp: Float = 1

    func prepare(_ format: AudioStreamBasicDescription) {
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        channels = max(Int(format.mChannelsPerFrame), 1)
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        version = -1
    }

    private func updateIfNeeded() {
        let state = EqualizerState.shared.current
        guard state.version != version else { return }
        version = state.version
        isFlat = state.gains.allSatisfy { $0 == 0 }
        preamp = pow(10, -max(state.gains.max() ?? 0, 0) * 0.7 / 20)
        if filters.count != Equalizer.frequencies.count || filters.first?.z1.count != channels {
            filters = Equalizer.frequencies.map { _ in Biquad(channels: channels) }
        }
        for (index, frequency) in Equalizer.frequencies.enumerated() {
            let kind: Biquad.Kind = index == 0 ? .lowShelf : index == Equalizer.frequencies.count - 1 ? .highShelf : .peak
            filters[index].set(kind, frequency: frequency, gain: state.gains[index], sampleRate: sampleRate)
        }
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard isFloat, frames > 0 else { return }
        updateIfNeeded()
        guard !isFlat else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        for (bufferIndex, buffer) in buffers.enumerated() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = interleaved ? max(Int(buffer.mNumberChannels), 1) : 1
            for offset in 0..<stride {
                let channel = min(interleaved ? offset : bufferIndex, channels - 1)
                var i = offset
                while i < frames * stride {
                    var sample = data[i] * preamp
                    for band in filters.indices { sample = filters[band].run(sample, channel: channel) }
                    data[i] = min(max(sample, -1), 1)
                    i += stride
                }
            }
        }
    }
}
