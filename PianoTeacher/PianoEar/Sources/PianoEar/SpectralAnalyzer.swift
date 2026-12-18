import Foundation

/// Turns a stream of mono samples into `AnalysisFrame`s, one per hop.
///
/// Two windows are used: a short one (about 85 ms) for keys from C3 up, and a
/// long one (about 170 ms) for the bass, where adjacent keys are only a few
/// hertz apart. For each window the magnitude spectrum is reduced to a list of
/// peaks with interpolated frequencies; each key's salience is the weighted
/// sum of the strongest peak found near each of its first few partials.
///
/// Working from peaks rather than raw bins is what keeps a loud C#4 from
/// lighting up C4: the C#4 peak sits 100 cents away from C4's band even
/// though their main lobes overlap.
///
/// Not thread safe. Feed it from a single queue (never the audio thread).
public final class SpectralAnalyzer {
    public let sampleRate: Double
    public let config: EarConfig
    public private(set) var tuning: Tuning

    /// Added to the internal sample clock to produce `AnalysisFrame.time`.
    public var timeOrigin: TimeInterval = 0

    public let hopSize: Int
    public let shortWindowSize: Int
    public let longWindowSize: Int

    private let shortSpec: Spectrum
    private let longSpec: Spectrum
    private var keyBands: [KeyBands] = []

    private var history: [Float]
    private var filled = 0
    private var sinceHop = 0
    private var samplesConsumed: Int64 = 0
    private var hopSumSquares: Double = 0
    private var hopPeak: Float = 0

    private var previousFluxDB: [Float]
    private var hasPreviousFlux = false
    private var fluxHistory: [Float] = []
    private var framesSinceOnset = Int.max / 2

    public init(sampleRate: Double, config: EarConfig = .default, tuning: Tuning = .standard) {
        self.sampleRate = sampleRate
        self.config = config
        self.tuning = tuning
        hopSize = max(1, Int((config.hopSeconds * sampleRate).rounded()))
        shortWindowSize = SpectralAnalyzer.nearestPowerOfTwo(config.shortWindowSeconds * sampleRate)
        longWindowSize = SpectralAnalyzer.nearestPowerOfTwo(config.longWindowSeconds * sampleRate)
        shortSpec = Spectrum(windowSize: shortWindowSize, fftSize: shortWindowSize * config.zeroPadFactor, sampleRate: sampleRate)
        longSpec = Spectrum(windowSize: longWindowSize, fftSize: longWindowSize * config.zeroPadFactor, sampleRate: sampleRate)
        history = [Float](repeating: 0, count: longWindowSize)
        previousFluxDB = [Float](repeating: 0, count: shortSpec.binCount)
        rebuildBands()
    }

    /// Changes the reference pitch (after tuning calibration).
    public func setTuning(_ tuning: Tuning) {
        self.tuning = tuning
        rebuildBands()
    }

    /// The time of the newest sample consumed, on the frame clock.
    public var currentTime: TimeInterval { timeOrigin + Double(samplesConsumed) / sampleRate }

    /// Feeds samples and returns any frames that became complete.
    public func process(_ samples: UnsafeBufferPointer<Float>) -> [AnalysisFrame] {
        var frames: [AnalysisFrame] = []
        var i = 0
        let n = samples.count
        while i < n {
            let take = min(hopSize - sinceHop, n - i)
            appendToHistory(UnsafeBufferPointer(rebasing: samples[i..<(i + take)]))
            for s in samples[i..<(i + take)] {
                hopSumSquares += Double(s * s)
                hopPeak = max(hopPeak, abs(s))
            }
            i += take
            sinceHop += take
            samplesConsumed += Int64(take)
            if sinceHop == hopSize {
                frames.append(analyzeFrame())
                sinceHop = 0
                hopSumSquares = 0
                hopPeak = 0
            }
        }
        return frames
    }

    public func process(_ samples: [Float]) -> [AnalysisFrame] {
        samples.withUnsafeBufferPointer { process($0) }
    }

    /// Clears all state (for example after an audio interruption).
    public func reset() {
        for i in history.indices { history[i] = 0 }
        filled = 0; sinceHop = 0; hasPreviousFlux = false
        fluxHistory.removeAll(keepingCapacity: true)
        framesSinceOnset = Int.max / 2
    }

    // MARK: - Internals

    private func appendToHistory(_ chunk: UnsafeBufferPointer<Float>) {
        let c = chunk.count
        guard c > 0 else { return }
        let cap = history.count
        history.withUnsafeMutableBufferPointer { h in
            if c >= cap {
                for j in 0..<cap { h[j] = chunk[c - cap + j] }
            } else {
                // Shift left and append. Cheap at these sizes (8192 floats).
                let base = h.baseAddress!
                base.update(from: base + c, count: cap - c)
                for j in 0..<c { h[cap - c + j] = chunk[j] }
            }
        }
        filled = min(cap, filled + c)
    }

    private func analyzeFrame() -> AnalysisFrame {
        history.withUnsafeBufferPointer { h in
            shortSpec.analyze(UnsafeBufferPointer(rebasing: h[(h.count - shortWindowSize)...]), minimumPeakDB: config.minimumPeakDB, maxHz: config.maxPartialHz * 1.1)
            longSpec.analyze(h, minimumPeakDB: config.minimumPeakDB, maxHz: 2000)
        }

        var salience = [Float](repeating: AnalysisFrame.silenceDB, count: Piano.keyCount)
        var fundamental = [Float](repeating: AnalysisFrame.silenceDB, count: Piano.keyCount)
        var strict = [Bool](repeating: false, count: Piano.keyCount)
        var own = [Bool](repeating: false, count: Piano.keyCount)
        var guardDB = [[Float]](repeating: [Float](repeating: AnalysisFrame.silenceDB, count: Piano.keyCount), count: 3)
        var cents = [Float](repeating: .nan, count: Piano.keyCount)
        let ratio = config.fundamentalMinRatio
        let weights = config.harmonicWeights
        var amps = [Float](repeating: 0, count: weights.count)

        for kb in keyBands {
            let spec = kb.useLong ? longSpec : shortSpec
            var weighted: Double = 0
            var strongest: Float = 0
            for (h, band) in kb.bands.enumerated() {
                let a = spec.strongestPeak(from: band.lo, to: band.hi)
                amps[h] = a
                weighted += Double(a) * weights[h]
                strongest = max(strongest, a)
            }
            for h in kb.bands.count..<amps.count { amps[h] = 0 }
            // Pitch: how far the strongest of the first three partials sits
            // from where this key's partial should be, in cents. A piano
            // holds it steady and close to 0; a voice wobbles and slides.
            var bestH = -1
            var bestA: Float = 0
            for h in 0..<min(3, kb.bands.count) where amps[h] > bestA { bestA = amps[h]; bestH = h }
            // Prefer the key's own fundamental: in a chord, upper partials
            // of different notes crowd together and blur the reading.
            if amps[0] > 0 && amps[0] >= 0.25 * bestA { bestH = 0 }
            if bestH >= 0, let hz = spec.strongestPeakHz(from: kb.bands[bestH].lo, to: kb.bands[bestH].hi) {
                let centre = (kb.bands[bestH].lo * kb.bands[bestH].hi).squareRoot()
                cents[Piano.index(kb.midi)] = Float(1200 * log2(hz / centre))
            }
            let threshold = Float(ratio) * strongest
            let fundOK = amps[0] > 0 && amps[0] >= threshold
            var ok = fundOK
            if !ok && kb.midi < config.weakFundamentalBelowMIDI && amps.count >= 3 {
                ok = amps[1] > 0 && amps[2] > 0 && amps[1] >= threshold && amps[2] >= threshold
            }
            let idx = Piano.index(kb.midi)
            salience[idx] = Float(20 * log10(max(weighted, 1e-12)))
            own[idx] = ok
            fundamental[idx] = amps[0] > 0 ? 20 * log10f(amps[0]) : AnalysisFrame.silenceDB
            strict[idx] = fundOK
            for h in 0..<min(3, kb.bands.count) {
                let a = kb.useLong ? shortSpec.strongestPeak(from: kb.shortBands[h].lo, to: kb.shortBands[h].hi) : amps[h]
                guardDB[h][idx] = a > 0 ? 20 * log10f(a) : AnalysisFrame.silenceDB
            }
        }

        let (flux, isOnset) = computeFlux()
        let rms = hopSize > 0 ? sqrt(hopSumSquares / Double(max(sinceHop, 1))) : 0
        return AnalysisFrame(
            time: currentTime,
            salienceDB: salience,
            isOwnNote: own,
            fundamentalDB: fundamental,
            guardPartialDB: guardDB,
            strictFundamental: strict,
            pitchCents: cents,
            flux: flux,
            isOnset: isOnset,
            rmsDB: Float(20 * log10(max(rms, 1e-10))),
            peakSample: hopPeak,
            isWarm: filled >= longWindowSize
        )
    }

    private func computeFlux() -> (Float, Bool) {
        let lo = max(1, Int(config.fluxLowHz / shortSpec.binHz))
        let hi = min(shortSpec.binCount - 1, Int(config.fluxHighHz / shortSpec.binHz))
        let floorDB = Float(config.fluxFloorDB)
        var sum: Float = 0
        shortSpec.magnitudes.withUnsafeBufferPointer { mags in
            previousFluxDB.withUnsafeMutableBufferPointer { prev in
                for k in lo...hi {
                    let db = max(20 * log10f(max(mags[k], 1e-12)), floorDB)
                    if hasPreviousFlux { sum += max(0, db - prev[k]) }
                    prev[k] = db
                }
            }
        }
        hasPreviousFlux = true
        let flux = sum / Float(hi - lo + 1)

        // Adaptive threshold from the median of recent flux values.
        var isOnset = false
        framesSinceOnset += 1
        if fluxHistory.count >= 5 {
            let median = fluxHistory.sorted()[fluxHistory.count / 2]
            let threshold = median * Float(config.fluxThresholdScale) + Float(config.fluxThresholdOffset)
            if flux > threshold && framesSinceOnset >= config.onsetMinGapFrames {
                isOnset = true
                framesSinceOnset = 0
            }
        }
        fluxHistory.append(flux)
        if fluxHistory.count > config.fluxMedianFrames { fluxHistory.removeFirst() }
        return (flux, isOnset)
    }

    private func rebuildBands() {
        var result: [KeyBands] = []
        for midi in config.lowestMIDI...config.highestMIDI {
            let f0 = tuning.frequency(midi)
            let b = config.inharmonicity(midi)
            var bands: [Band] = []
            for h in 1...config.harmonicWeights.count {
                let n = Double(h)
                let f = n * f0 * (1 + b * n * n).squareRoot()
                if f > config.maxPartialHz || f > sampleRate / 2 * 0.95 { break }
                let cents = h == 1 ? config.fundamentalToleranceCents : config.partialToleranceCents
                let k = pow(2, cents / 1200)
                bands.append(Band(lo: f / k, hi: f * k))
            }
            result.append(KeyBands(midi: midi, useLong: midi < config.longWindowBelowMIDI, bands: bands, shortBands: bands))
        }
        keyBands = result
    }

    static func nearestPowerOfTwo(_ x: Double) -> Int {
        let p = log2(max(x, 16)).rounded()
        return 1 << Int(p)
    }
}

private struct Band { let lo: Double; let hi: Double }

private struct KeyBands {
    let midi: Int
    let useLong: Bool
    let bands: [Band]
    /// The same partial bands, for reading bass keys off the short window.
    let shortBands: [Band]
}

/// One window size: Hann window, FFT, and the resulting list of peaks.
final class Spectrum {
    let windowSize: Int
    let fftSize: Int
    let sampleRate: Double
    let binHz: Double
    var binCount: Int { fftSize / 2 }

    private let fft: RealFFT
    private let window: [Float]
    private let amplitudeScale: Float
    private var input: [Float]
    var magnitudes: [Float]

    /// Peaks sorted by frequency.
    private(set) var peakHz: [Double] = []
    private(set) var peakAmp: [Float] = []

    init(windowSize: Int, fftSize: Int, sampleRate: Double) {
        self.windowSize = windowSize
        self.fftSize = fftSize
        self.sampleRate = sampleRate
        binHz = sampleRate / Double(fftSize)
        fft = RealFFT(size: fftSize)
        window = (0..<windowSize).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(windowSize))) }
        // A sine of amplitude A produces a peak of A * sum(window) / 2.
        amplitudeScale = 2 / window.reduce(0, +)
        input = [Float](repeating: 0, count: fftSize)
        magnitudes = [Float](repeating: 0, count: fftSize / 2)
        peakHz.reserveCapacity(512)
        peakAmp.reserveCapacity(512)
    }

    /// Windows the newest `windowSize` samples of `samples`, takes the
    /// spectrum and finds its peaks.
    func analyze(_ samples: UnsafeBufferPointer<Float>, minimumPeakDB: Double, maxHz: Double) {
        let offset = samples.count - windowSize
        input.withUnsafeMutableBufferPointer { inp in
            for i in 0..<windowSize { inp[i] = samples[offset + i] * window[i] }
            // The tail stays zero (padding).
        }
        input.withUnsafeBufferPointer { inp in
            magnitudes.withUnsafeMutableBufferPointer { out in
                fft.magnitudes(of: inp, into: out)
            }
        }
        findPeaks(minimumPeakDB: minimumPeakDB, maxHz: maxHz)
    }

    private func findPeaks(minimumPeakDB: Double, maxHz: Double) {
        peakHz.removeAll(keepingCapacity: true)
        peakAmp.removeAll(keepingCapacity: true)
        let minMag = Float(pow(10, minimumPeakDB / 20)) / amplitudeScale
        let last = min(binCount - 2, Int(maxHz / binHz) + 2)
        guard last > 2 else { return }
        magnitudes.withUnsafeBufferPointer { m in
            for k in 2...last {
                let c = m[k]
                guard c > minMag, c > m[k - 1], c >= m[k + 1] else { continue }
                // Parabolic interpolation on the log magnitude.
                let a = 20 * log10f(max(m[k - 1], 1e-20))
                let b = 20 * log10f(c)
                let g = 20 * log10f(max(m[k + 1], 1e-20))
                let denom = a - 2 * b + g
                let p: Float = denom != 0 ? 0.5 * (a - g) / denom : 0
                let peakDB = b - 0.25 * (a - g) * p
                peakHz.append((Double(k) + Double(p)) * binHz)
                peakAmp.append(powf(10, peakDB / 20) * amplitudeScale)
            }
        }
    }

    /// Frequency of the strongest peak in [lo, hi], or nil.
    func strongestPeakHz(from lo: Double, to hi: Double) -> Double? {
        var low = 0, high = peakHz.count
        while low < high {
            let mid = (low + high) / 2
            if peakHz[mid] < lo { low = mid + 1 } else { high = mid }
        }
        var best: Float = 0
        var hz: Double?
        var i = low
        while i < peakHz.count && peakHz[i] <= hi {
            if peakAmp[i] > best { best = peakAmp[i]; hz = peakHz[i] }
            i += 1
        }
        return hz
    }

    /// Amplitude of the strongest peak with frequency in [lo, hi], or 0.
    func strongestPeak(from lo: Double, to hi: Double) -> Float {
        // Binary search for the first peak at or above `lo`.
        var low = 0, high = peakHz.count
        while low < high {
            let mid = (low + high) / 2
            if peakHz[mid] < lo { low = mid + 1 } else { high = mid }
        }
        var best: Float = 0
        var i = low
        while i < peakHz.count && peakHz[i] <= hi {
            best = max(best, peakAmp[i])
            i += 1
        }
        return best
    }
}
