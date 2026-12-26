import Foundation
import AVFoundation
import Accelerate

/// How a song sounds, measured from its 30-second Deezer preview.
/// Songs that sound alike have nearby numbers, whatever their genre label says.
nonisolated struct AcousticFeatures: Codable, Sendable {
    /// Average loudness, in decibels (quiet ballad ≈ −25, loud rock ≈ −10).
    var loudness: Float
    /// How much the loudness moves around (calm ≈ low, punchy ≈ high).
    var dynamics: Float
    /// Where most of the sound sits: low = dark and warm, high = bright.
    var brightness: Float
    /// The frequency below which 85% of the sound lies, from 0 to 1.
    var rolloff: Float
    /// Noisiness: high for drums, distortion and hi-hats, low for pure tones and voices.
    var noisiness: Float
    /// Share of the sound below 250 Hz.
    var bass: Float
    /// Beats per minute, folded into 70–140 so double-time and half-time match.
    var tempo: Float
    /// How clear and steady the beat is, from 0 (none) to 1 (strong).
    var beatStrength: Float

    var vector: [Float] { [loudness, dynamics, brightness, rolloff, noisiness, bass, tempo, beatStrength] }

    /// How much each measure counts when comparing songs.
    static let weights: [Float] = [1.0, 0.7, 1.2, 0.8, 0.9, 1.2, 1.1, 0.9]
}

/// Measures songs and remembers the results, so each preview is downloaded and analyzed only once.
nonisolated enum AcousticAnalyzer {
    private static let cacheFile: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "iMusic", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "Acoustic Features.json")
    }()

    private static let cache = Cache()

    /// Thread-safe store of measured songs, keyed by Deezer song ID.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: AcousticFeatures]
        private var unsaved = 0

        init() {
            let data = (try? Data(contentsOf: AcousticAnalyzer.cacheFile)) ?? Data()
            values = (try? JSONDecoder().decode([String: AcousticFeatures].self, from: data)) ?? [:]
        }

        subscript(id: String) -> AcousticFeatures? {
            get { lock.withLock { values[id] } }
            set { lock.withLock { values[id] = newValue; unsaved += 1 } }
        }

        func save() {
            let data: Data? = lock.withLock {
                guard unsaved > 0 else { return nil }
                unsaved = 0
                // Keep the file small: a few thousand songs is plenty.
                if values.count > 4000 { values = Dictionary(uniqueKeysWithValues: values.prefix(3000).map { ($0.key, $0.value) }) }
                return try? JSONEncoder().encode(values)
            }
            if let data { try? data.write(to: AcousticAnalyzer.cacheFile, options: .atomic) }
        }
    }

    /// Features of many songs, four at a time. Songs that fail are left out.
    @concurrent static func features(of songs: [(id: String, preview: String)]) async -> [String: AcousticFeatures] {
        var result: [String: AcousticFeatures] = [:]
        var waiting = songs[...]
        await withTaskGroup(of: (String, AcousticFeatures?).self) { group in
            func addNext() {
                guard let song = waiting.popFirst() else { return }
                group.addTask { (song.id, await features(id: song.id, preview: song.preview)) }
            }
            for _ in 0..<4 { addNext() }
            for await (id, features) in group {
                if let features { result[id] = features }
                addNext()
            }
        }
        cache.save()
        return result
    }

    @concurrent static func features(id: String, preview: String) async -> AcousticFeatures? {
        if let known = cache[id] { return known }
        guard let url = URL(string: preview), !preview.isEmpty,
              let (file, response) = try? await URLSession.shared.download(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        // The download has no extension; AVAudioFile needs one to read the MP3.
        let mp3 = file.appendingPathExtension("mp3")
        guard (try? FileManager.default.moveItem(at: file, to: mp3)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: mp3) }
        guard let measured = measure(mp3) else { return nil }
        cache[id] = measured
        return measured
    }

    // MARK: Measuring

    private static let frameSize = 2048
    private static let hop = 1024

    /// Reads the audio as mono and measures it frame by frame.
    static func measure(_ file: URL) -> AcousticFeatures? {
        guard let audio = try? AVAudioFile(forReading: file),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat,
                                            frameCapacity: AVAudioFrameCount(min(audio.length, Int64(audio.processingFormat.sampleRate * 31)))),
              (try? audio.read(into: buffer)) != nil,
              let channels = buffer.floatChannelData else { return nil }
        let count = Int(buffer.frameLength), channelCount = Int(buffer.format.channelCount)
        let rate = Float(buffer.format.sampleRate)
        guard count > frameSize * 8 else { return nil }

        var mono = [Float](repeating: 0, count: count)
        for c in 0..<channelCount {
            vDSP.add(mono, UnsafeBufferPointer(start: channels[c], count: count), result: &mono)
        }
        vDSP.multiply(1 / Float(channelCount), mono, result: &mono)

        guard let dft = try? vDSP.DiscreteFourierTransform(previous: nil, count: frameSize, direction: .forward,
                                                           transformType: .complexComplex, ofType: Float.self) else { return nil }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: frameSize, isHalfWindow: false)
        let bins = frameSize / 2
        let binWidth = rate / Float(frameSize)
        let bassBins = Int(250 / binWidth)
        let zeros = [Float](repeating: 0, count: frameSize)
        var outReal = [Float](repeating: 0, count: frameSize), outImag = [Float](repeating: 0, count: frameSize)

        var energies: [Float] = [], centroids: [Float] = [], rolloffs: [Float] = [], crossings: [Float] = [], bassShares: [Float] = []
        var flux: [Float] = []
        var previous = [Float](repeating: 0, count: bins)

        var start = 0
        while start + frameSize <= count {
            let frame = Array(mono[start..<start + frameSize])
            let rms = vDSP.rootMeanSquare(frame)
            energies.append(rms)

            var crossingCount = 0
            for i in 1..<frameSize where (frame[i] >= 0) != (frame[i - 1] >= 0) { crossingCount += 1 }
            crossings.append(Float(crossingCount) / Float(frameSize))

            let windowed = vDSP.multiply(frame, window)
            dft.transform(inputReal: windowed, inputImaginary: zeros, outputReal: &outReal, outputImaginary: &outImag)
            var magnitudes = [Float](repeating: 0, count: bins)
            for k in 0..<bins { magnitudes[k] = (outReal[k] * outReal[k] + outImag[k] * outImag[k]).squareRoot() }
            let total = vDSP.sum(magnitudes)

            if total > 1e-4 {
                var weighted: Float = 0
                for k in 0..<bins { weighted += Float(k) * magnitudes[k] }
                centroids.append(weighted / total / Float(bins))
                var running: Float = 0, rollBin = bins - 1
                for k in 0..<bins {
                    running += magnitudes[k]
                    if running >= total * 0.85 { rollBin = k; break }
                }
                rolloffs.append(Float(rollBin) / Float(bins))
                bassShares.append(vDSP.sum(magnitudes[1...max(bassBins, 1)]) / total)
            }

            // Spectral flux: how much new sound starts in this frame. Peaks are beats and notes.
            var rise: Float = 0
            for k in 0..<bins { rise += max(magnitudes[k] - previous[k], 0) }
            flux.append(rise)
            previous = magnitudes
            start += hop
        }
        guard !energies.isEmpty, !centroids.isEmpty else { return nil }

        let meanEnergy = vDSP.mean(energies)
        let loudness = 20 * log10(max(meanEnergy, 1e-6))
        let deviation = (vDSP.meanSquare(vDSP.add(-meanEnergy, energies))).squareRoot()
        let (tempo, beatStrength) = estimateTempo(flux, framesPerSecond: rate / Float(hop))

        return AcousticFeatures(
            loudness: loudness,
            dynamics: deviation / max(meanEnergy, 1e-6),
            brightness: vDSP.mean(centroids),
            rolloff: vDSP.mean(rolloffs),
            noisiness: vDSP.mean(crossings),
            bass: bassShares.isEmpty ? 0 : vDSP.mean(bassShares),
            tempo: tempo,
            beatStrength: beatStrength)
    }

    /// Finds the most regular repeat in the onset curve (autocorrelation) between 60 and 180 BPM.
    private static func estimateTempo(_ flux: [Float], framesPerSecond: Float) -> (Float, Float) {
        guard flux.count > 64 else { return (100, 0) }
        let mean = vDSP.mean(flux)
        let centred = vDSP.add(-mean, flux)
        let energy = vDSP.dot(centred, centred)
        guard energy > 0 else { return (100, 0) }
        let minLag = Int(framesPerSecond * 60 / 180), maxLag = min(Int(framesPerSecond * 60 / 60), centred.count / 2)
        guard minLag < maxLag else { return (100, 0) }
        var bestLag = minLag, best: Float = -1
        for lag in minLag...maxLag {
            let score = vDSP.dot(Array(centred[0..<(centred.count - lag)]), Array(centred[lag...])) / energy
            if score > best { best = score; bestLag = lag }
        }
        var bpm = 60 * framesPerSecond / Float(bestLag)
        while bpm > 140 { bpm /= 2 }
        while bpm < 70 { bpm *= 2 }
        return (bpm, max(min(best * 2, 1), 0))
    }

    // MARK: Comparing

    /// Scales every measure so it counts fairly (a tempo of 120 shouldn't outweigh a brightness of 0.1),
    /// using the spread of the songs being compared.
    static func normalizer(for all: [AcousticFeatures]) -> ([Float]) -> [Float] {
        let vectors = all.map(\.vector)
        guard let size = vectors.first?.count, vectors.count > 1 else { return { $0 } }
        var means = [Float](repeating: 0, count: size), spreads = [Float](repeating: 1, count: size)
        for i in 0..<size {
            let column = vectors.map { $0[i] }
            means[i] = vDSP.mean(column)
            let deviation = (vDSP.meanSquare(vDSP.add(-means[i], column))).squareRoot()
            spreads[i] = deviation > 1e-6 ? deviation : 1
        }
        return { vector in (0..<size).map { (vector[$0] - means[$0]) / spreads[$0] * AcousticFeatures.weights[$0] } }
    }

    /// 1 for identical sound, falling towards 0 as songs sound more different.
    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        let distance = vDSP.distanceSquared(a, b).squareRoot()
        return 1 / (1 + distance / 2)
    }

    /// The average sound of several songs, weighted.
    static func centre(_ vectors: [(vector: [Float], weight: Float)]) -> [Float]? {
        guard let size = vectors.first?.vector.count else { return nil }
        let total = vectors.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        return (0..<size).map { i in vectors.reduce(0) { $0 + $1.vector[i] * $1.weight } / total }
    }
}
