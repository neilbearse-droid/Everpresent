import Foundation

/// Everything measured on the calibration screen, saved per piano.
public struct Calibration: Sendable, Codable, Equatable {
    public var noiseFloor: NoiseFloor
    public var tuning: Tuning
    public var measuredAt: Date

    public init(noiseFloor: NoiseFloor, tuning: Tuning, measuredAt: Date = Date()) {
        self.noiseFloor = noiseFloor
        self.tuning = tuning
        self.measuredAt = measuredAt
    }
}

/// The measurements behind the calibration screen. Pure functions over
/// recorded samples, so they can be tested with synthetic audio.
public enum CalibrationAnalysis {

    /// Accepted range for the piano's A4.
    public static let acceptedA4 = 430.0...446.0

    public enum TuningResult: Sendable, Equatable {
        case ok(Tuning)
        /// Nothing clear was heard near A4.
        case noNote
        /// A note was heard but it is not an A between 430 and 446 Hz (Hz found).
        case outOfRange(Double)
    }

    /// Estimates the reference pitch from a recording of the A above middle C.
    ///
    /// Finds the loudest moment, analyses about 0.7 s from shortly after it
    /// with a long, heavily padded FFT, and reads the strongest peak between
    /// 400 and 480 Hz. The 2nd partial is used as a cross-check.
    public static func estimateTuning(samples: [Float], sampleRate: Double) -> TuningResult {
        let windowSize = 32768
        guard samples.count >= windowSize / 2 else { return .noNote }

        // Loudest 10 ms block marks the strike.
        let block = max(1, Int(sampleRate * 0.01))
        var bestBlock = 0
        var bestEnergy: Float = 0
        var i = 0
        while i + block <= samples.count {
            var e: Float = 0
            for j in i..<(i + block) { e += samples[j] * samples[j] }
            if e > bestEnergy { bestEnergy = e; bestBlock = i }
            i += block
        }
        let start = min(bestBlock + Int(sampleRate * 0.05), max(0, samples.count - windowSize))
        var segment = [Float](repeating: 0, count: windowSize)
        for j in 0..<windowSize where start + j < samples.count { segment[j] = samples[start + j] }

        let spec = Spectrum(windowSize: windowSize, fftSize: windowSize * 4, sampleRate: sampleRate)
        segment.withUnsafeBufferPointer { spec.analyze($0, minimumPeakDB: -100, maxHz: 1000) }

        guard let (f1, a1) = spec.strongestPeakWithFrequency(from: 400, to: 480), a1 > 1e-4 else { return .noNote }
        // Partial n of a string sits at n * f0 * sqrt(1 + B n^2); undo that to get f0.
        let b = EarConfig.default.inharmonicity(69)
        var estimate = f1 / (1 + b).squareRoot()
        // If the second partial is clear, average it in as a cross-check.
        if let (f2, a2) = spec.strongestPeakWithFrequency(from: f1 * 2 * 0.99, to: f1 * 2 * 1.01), a2 > a1 * 0.1 {
            let fromSecond = f2 / (2 * (1 + 4 * b).squareRoot())
            estimate = (2 * estimate + fromSecond) / 3
        }
        guard acceptedA4.contains(estimate) else { return .outOfRange(estimate) }
        return .ok(Tuning(a4Hz: estimate))
    }

    public struct LevelCheck: Sendable, Equatable {
        /// How far the note stood above the noise floor, in dB.
        public var marginDB: Float
        /// Largest sample magnitude seen (1.0 is full scale).
        public var peakSample: Float
        public var isUsable: Bool
        public var isClipping: Bool
    }

    /// Checks a recording of one note: is it clearly above the room noise,
    /// and not clipping?
    public static func levelCheck(frames: [AnalysisFrame], midi: Int, floor: NoiseFloor,
                                  config: EarConfig = .default) -> LevelCheck {
        let k = Piano.index(midi)
        let best = frames.map { $0.salienceDB[k] - floor.keyDB[k] }.max() ?? -200
        let peak = frames.map(\.peakSample).max() ?? 0
        let clipping = peak >= 0.99
        return LevelCheck(marginDB: best, peakSample: peak,
                          isUsable: best >= Float(config.presenceDB + 6) && !clipping,
                          isClipping: clipping)
    }
}

extension Spectrum {
    /// Frequency and amplitude of the strongest peak in [lo, hi].
    func strongestPeakWithFrequency(from lo: Double, to hi: Double) -> (Double, Float)? {
        var best: (Double, Float)?
        for (f, a) in zip(peakHz, peakAmp) where f >= lo && f <= hi {
            if best == nil || a > best!.1 { best = (f, a) }
        }
        return best
    }
}
