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

    private let karaokeLock = OSAllocatedUnfairLock(initialState: false)
    /// Karaoke: turns down the singer (sound in the middle of the stereo picture).
    var karaoke: Bool {
        get { karaokeLock.withLock { $0 } }
        set { karaokeLock.withLock { $0 = newValue } }
    }

    func set(_ gains: [Float]) {
        lock.withLock { $0 = (gains, $0.version + 1) }
    }
}

/// Adds the equalizer to songs played with AVPlayer. Runs on the audio thread, so nothing here
/// touches the main actor. YouTube songs played in the web player aren't affected.
nonisolated enum Equalizer {
    static let frequencies: [Double] = [60, 250, 1000, 4000, 12000]

    /// Attaches the equalizer to an item. Safe to call while it already plays.
    @MainActor static func attach(to item: AVPlayerItem) async {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
              let tap = makeTap() else { return }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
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

    enum Kind { case lowShelf, peak, highShelf, lowPass }

    mutating func set(_ kind: Kind, frequency: Double, gain: Float, sampleRate: Double) {
        let a = pow(10, Double(gain) / 40)
        let w = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
        let cosW = cos(w), sinW = sin(w)
        var (nb0, nb1, nb2, na0, na1, na2): (Double, Double, Double, Double, Double, Double)
        switch kind {
        case .lowPass:
            let alpha = sinW / (2 * 0.7071) // Butterworth
            (nb0, nb1, nb2) = ((1 - cosW) / 2, 1 - cosW, (1 - cosW) / 2)
            (na0, na1, na2) = (1 + alpha, -2 * cosW, 1 - alpha)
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
    /// How far karaoke is turned on, 0 to 1, moved gradually so switching doesn't click.
    private var karaokeMix: Float = 0
    /// Two steep low-pass filters in a row, to keep the bass (also in the middle) when the voice is removed.
    private var bassFilters: [Biquad] = []
    private var isFlat = true
    /// Turned down before boosting, so loud songs don't distort.
    private var preamp: Float = 1

    func prepare(_ format: AudioStreamBasicDescription) {
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        channels = max(Int(format.mChannelsPerFrame), 1)
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        bassFilters = []
        isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        version = -1
    }

    /// Studio recordings put the lead voice in the middle, equally in both speakers, so
    /// left minus right cancels it, while instruments panned to the sides stay.
    /// The bass is also in the middle, so it's filtered out first and added back.
    private func removeVocalsIfNeeded(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let target: Float = EqualizerState.shared.karaoke && channels == 2 ? 1 : 0
        guard target > 0 || karaokeMix > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, stride: Int
        if interleaved {
            guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
            (left, right, stride) = (data, data + 1, 2)
        } else {
            guard buffers.count >= 2, let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return }
            (left, right, stride) = (l, r, 1)
        }
        if bassFilters.isEmpty {
            // Bass below about 120 Hz, falling off steeply so the voice doesn't come back through it.
            bassFilters = (0..<2).map { _ in
                var filter = Biquad(channels: 1)
                filter.set(.lowPass, frequency: 120, gain: 0, sampleRate: sampleRate)
                return filter
            }
        }
        let step: Float = 1 / Float(sampleRate * 0.3) // fades in or out over 0.3 seconds
        for i in 0..<frames {
            let l = left[i * stride], r = right[i * stride]
            var bass = (l + r) * 0.5
            for f in bassFilters.indices { bass = bassFilters[f].run(bass, channel: 0) }
            // Left minus right: whatever is equally in both, the voice, cancels out.
            let side = (l - r) * 0.5 * 1.4
            karaokeMix += karaokeMix < target ? min(step, target - karaokeMix) : -min(step, karaokeMix - target)
            left[i * stride] = l + (bass + side - l) * karaokeMix
            right[i * stride] = r + (bass - side - r) * karaokeMix
        }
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
        removeVocalsIfNeeded(list, frames: frames)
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
