import Foundation
import PianoEar

/// A deterministic random number generator (SplitMix64), so every synthetic
/// fixture is identical from run to run.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func uniform(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &self) }
    /// Roughly normal, mean 0, standard deviation 1.
    public mutating func gaussian() -> Double {
        var s = 0.0
        for _ in 0..<6 { s += Double.random(in: -1...1, using: &self) }
        return s / 2
    }
}

/// One key press.
public struct SynthNote: Sendable {
    public var midi: Int
    /// Seconds from the start of the clip.
    public var start: Double
    /// 0...1. 0.15 is soft, 0.4 medium, 0.85 loud.
    public var velocity: Double
    /// When the key is let go (nil: held to the end). With the pedal down
    /// the note keeps ringing regardless.
    public var release: Double?

    public init(midi: Int, start: Double, velocity: Double = 0.4, release: Double? = nil) {
        self.midi = midi; self.start = start; self.velocity = velocity; self.release = release
    }
}

/// The imaginary piano and room.
public struct SynthPiano: Sendable {
    /// Reference pitch of this piano.
    public var a4Hz: Double = 440
    /// Each note is randomly out of tune by up to this many cents.
    public var noteDetuneCents: Double = 3
    /// The two strings of a note differ by up to this many cents (beating).
    public var unisonSpreadCents: Double = 0.8
    /// Multiplies the textbook inharmonicity by a random factor in this range.
    public var inharmonicityScale: ClosedRange<Double> = 0.6...1.6
    /// Random level variation per partial, in dB (standard deviation).
    public var partialJitterDB: Double = 3
    /// Background noise RMS in dBFS.
    public var noiseDBFS: Double = -66
    /// Mains hum level in dBFS (0 to disable: use -200).
    public var humDBFS: Double = -80
    public var pedal: Bool = false

    public init() {}
}

/// Synthesises piano-like tones: sums of decaying, slightly inharmonic
/// partials with two-string beating, a hammer thump, and room noise.
/// Not a good-sounding piano; a good stand-in for what the analyser sees.
public enum PianoSynth {

    public static func render(notes: [SynthNote], duration: Double, sampleRate: Double = 48000,
                              piano: SynthPiano = SynthPiano(), seed: UInt64) -> [Float] {
        var rng = SeededRandom(seed: seed)
        let count = Int(duration * sampleRate)
        var out = [Double](repeating: 0, count: count)
        for note in notes {
            renderNote(note, into: &out, sampleRate: sampleRate, piano: piano, rng: &rng)
        }
        addNoise(into: &out, sampleRate: sampleRate, piano: piano, rng: &rng)
        return out.map { Float(max(-1, min(1, $0))) }
    }

    static func renderNote(_ note: SynthNote, into out: inout [Double], sampleRate: Double,
                           piano: SynthPiano, rng: inout SeededRandom) {
        let m = note.midi
        let v = max(0.01, min(1, note.velocity))
        let detune = rng.uniform(-piano.noteDetuneCents...piano.noteDetuneCents)
        let f0 = piano.a4Hz * pow(2, (Double(m) - 69) / 12) * pow(2, detune / 1200)
        let b = EarConfig.default.inharmonicity(m) * rng.uniform(piano.inharmonicityScale)
        let gain = 0.5 * pow(v, 1.6)
        let brightness = 1.5 - 0.7 * v                    // louder is brighter
        let startIndex = Int(note.start * sampleRate)
        guard startIndex < out.count else { return }

        // Partial amplitudes.
        var partials: [(freq: Double, amp: Double)] = []
        for n in 1...16 {
            let nn = Double(n)
            let f = nn * f0 * (1 + b * nn * nn).squareRoot()
            if f > min(10000, sampleRate * 0.45) { break }
            var a = pow(nn, -brightness) * pow(10, rng.gaussian() * piano.partialJitterDB / 20)
            if n == 1 && m < 48 { a *= 0.1 + 0.5 * Double(m - 36) / 12 }   // weak bass fundamentals
            if n == 2 && m < 40 { a *= 0.7 }
            partials.append((f, a))
        }
        let norm = partials.reduce(0) { $0 + $1.amp }
        guard norm > 0 else { return }

        let releaseIndex = note.release.map { Int($0 * sampleRate) } ?? Int.max
        let damped = !piano.pedal && releaseIndex != Int.max
        let attack = max(1, Int(0.003 * sampleRate))

        for p in partials {
            let tauSlow = min(12, max(0.3, 4.0 * pow(p.freq / 261.6, -0.7)))
            let tauFast = tauSlow / 6
            let amp = gain * p.amp / norm
            let spread = rng.uniform(0...piano.unisonSpreadCents)
            // One hammer strikes both strings at once, so they start in phase.
            let phase = rng.uniform(0...(2 * Double.pi))
            for cents in [-spread / 2, spread / 2] {
                let f = p.freq * pow(2, cents / 1200)
                let w = 2 * Double.pi * f / sampleRate
                let cw = cos(w), sw = sin(w)
                var c = cos(phase), s = sin(phase)
                let fastDecay = exp(-1 / (tauFast * sampleRate))
                let slowDecay = exp(-1 / (tauSlow * sampleRate))
                let releaseDecay = exp(-1 / (0.08 * sampleRate))
                var fast = 0.7 * amp / 2, slow = 0.3 * amp / 2
                var rel = 1.0
                var i = startIndex
                var k = 0
                while i < out.count {
                    let ramp = k < attack ? Double(k) / Double(attack) : 1
                    out[i] += (fast + slow) * rel * ramp * s
                    let nc = c * cw - s * sw
                    s = s * cw + c * sw
                    c = nc
                    fast *= fastDecay; slow *= slowDecay
                    if damped && i >= releaseIndex { rel *= releaseDecay }
                    if (fast + slow) * rel < 1e-7 { break }
                    if k & 1023 == 1023 {                  // keep the phasor on the unit circle
                        let r = 1 / (c * c + s * s).squareRoot()
                        c *= r; s *= r
                    }
                    i += 1; k += 1
                }
            }
        }

        // Hammer thump: a short burst of low-passed noise.
        let thumpLength = Int(0.02 * sampleRate)
        var lp = 0.0
        for k in 0..<thumpLength where startIndex + k < out.count {
            let white = rng.uniform(-1...1)
            lp += 0.15 * (white - lp)
            let env = exp(-Double(k) / (0.004 * sampleRate))
            out[startIndex + k] += 0.06 * gain * env * lp
        }
    }

    static func addNoise(into out: inout [Double], sampleRate: Double, piano: SynthPiano, rng: inout SeededRandom) {
        let noiseAmp = pow(10, piano.noiseDBFS / 20) * 3.0.squareRoot() // uniform noise RMS = amp/sqrt(3)
        let humAmp = pow(10, piano.humDBFS / 20) * 2.0.squareRoot()
        var rumble = 0.0
        for i in out.indices {
            let white = rng.uniform(-1...1)
            rumble += 0.02 * (white - rumble)
            out[i] += noiseAmp * (0.7 * white + 2.0 * rumble)
            if humAmp > 1e-9 {
                let t = Double(i) / sampleRate
                out[i] += humAmp * (sin(2 * .pi * 60 * t) + 0.5 * sin(2 * .pi * 120 * t))
            }
        }
    }
}
