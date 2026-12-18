import Foundation

/// A rough human voice for testing the ear: a glottal pulse train shaped by
/// vowel formants, with the things that make a voice not a piano: pitch
/// that wanders (speech intonation, singing vibrato, jitter), a soft
/// attack, a level that wobbles, consonant noise between syllables.
public struct SynthVoice: Sendable {
    public enum Style: Sendable { case speech, singing }
    public var style: Style = .speech
    /// Typical pitch in Hz: ~110 man, ~210 woman, ~280 child.
    public var baseHz: Double = 210
    /// Peak level in dBFS.
    public var levelDBFS: Double = -18
    public init(style: Style = .speech, baseHz: Double = 210, levelDBFS: Double = -18) {
        self.style = style; self.baseHz = baseHz; self.levelDBFS = levelDBFS
    }
}

public enum VoiceSynth {
    /// Formants (Hz) for a few vowels: ah, ee, oo, eh, oh.
    static let vowels: [[(f: Double, bw: Double, gain: Double)]] = [
        [(730, 90, 1), (1090, 110, 0.5), (2440, 170, 0.25)],
        [(270, 60, 1), (2290, 100, 0.35), (3010, 150, 0.2)],
        [(300, 60, 1), (870, 90, 0.3), (2240, 150, 0.1)],
        [(530, 70, 1), (1840, 110, 0.45), (2480, 160, 0.25)],
        [(570, 80, 1), (840, 90, 0.6), (2410, 170, 0.15)],
    ]

    /// Renders `duration` seconds of voice starting at `start`.
    public static func render(_ voice: SynthVoice, start: Double, duration: Double, total: Double,
                              sampleRate: Double = 48000, seed: UInt64) -> [Float] {
        var rng = SeededRandom(seed: seed)
        let n = Int(total * sampleRate)
        var out = [Float](repeating: 0, count: n)
        // Syllables: speech is many short ones with gaps; singing is a few long notes.
        var t = start
        let end = start + duration
        var phase = 0.0
        while t < end - 0.08 {
            let syl: Double
            let gap: Double
            if voice.style == .speech {
                syl = rng.uniform(0.12...0.32); gap = rng.uniform(0.02...0.12)
            } else {
                syl = rng.uniform(0.5...1.1); gap = rng.uniform(0.05...0.2)
            }
            let s0 = Int(t * sampleRate), s1 = min(n, Int(min(end, t + syl) * sampleRate))
            guard s1 > s0 else { break }
            let vowel = vowels[Int(rng.next() % UInt64(vowels.count))]
            // Pitch: speech glides (up or down a few semitones), singing holds
            // one note with vibrato.
            let startSemis = voice.style == .speech ? rng.uniform(-4...4) : rng.uniform(-5...5).rounded() + rng.uniform(-0.4...0.4)
            let glide = voice.style == .speech ? rng.uniform(-6...6) : 0
            let vibRate = rng.uniform(4.8...6.5), vibCents = voice.style == .singing ? rng.uniform(25...60) : 0
            let attack = voice.style == .speech ? rng.uniform(0.02...0.06) : rng.uniform(0.05...0.12)
            let release = rng.uniform(0.03...0.08)
            // A consonant burst before some syllables.
            if voice.style == .speech, rng.uniform(0...1) < 0.5 {
                let b = max(0, s0 - Int(0.03 * sampleRate))
                for i in b..<s0 { out[i] += Float(rng.gaussian() * pow(10, (voice.levelDBFS - 14) / 20)) }
            }
            var jitter = 0.0
            let amp = pow(10, voice.levelDBFS / 20)
            for i in s0..<s1 {
                let local = Double(i - s0) / sampleRate
                let frac = local / max(syl, 0.01)
                if i % 64 == 0 { jitter = jitter * 0.9 + rng.gaussian() * 3 }   // a few cents of wander
                let cents = (startSemis + glide * frac) * 100 + vibCents * sin(2 * .pi * vibRate * local) + jitter
                let f0 = voice.baseHz * pow(2, cents / 1200)
                phase += 2 * .pi * f0 / sampleRate
                if phase > 2 * .pi * 1000 { phase -= 2 * .pi * 1000 }
                // Sum harmonics through the formant filter.
                var s = 0.0
                var h = 1
                while Double(h) * f0 < 5000 && h <= 40 {
                    let fh = Double(h) * f0
                    var g = 0.0
                    for fm in vowel { g += fm.gain / (1 + pow((fh - fm.f) / fm.bw, 2)) }
                    s += (g + 0.02) / pow(Double(h), 1.0) * sin(Double(h) * phase)
                    h += 1
                }
                var env = min(1, local / attack) * min(1, (syl - local) / release)
                env *= 1 + 0.15 * sin(2 * .pi * 3.1 * local)          // level wobble
                out[i] += Float(amp * max(0, env) * s * 0.6)
            }
            t += syl + gap
        }
        return out
    }
}
