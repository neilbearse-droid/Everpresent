import Foundation

/// The teacher's singing voice: a clean, warm piano-like tone used for
/// demonstrations through the iPad speaker.
///
/// Additive synthesis: each note is a handful of slightly stretched
/// harmonics that die away, upper ones faster, like a real string. It is
/// gentle on a small speaker and in tune with the kids' piano, because the
/// reference pitch comes from calibration.
public enum DemoVoice {

    /// Renders the notes to mono samples in -1...1.
    /// - Parameters:
    ///   - a4Hz: the family piano's reference pitch, so the demo matches it.
    ///   - tail: extra silence-to-ring time after the last note ends.
    public static func render(_ notes: [DemoNote], sampleRate: Double = 48000,
                              a4Hz: Double = 440, tail: Double = 0.35) -> [Float] {
        let end = (notes.map { $0.start + $0.duration }.max() ?? 0) + tail
        let count = max(1, Int(end * sampleRate))
        var out = [Double](repeating: 0, count: count)
        // Chords get a little quieter per note so they do not clip.
        for note in notes { add(note, into: &out, sampleRate: sampleRate, a4Hz: a4Hz) }
        let peak = out.reduce(0) { max($0, abs($1)) }
        let gain = peak > 0 ? 0.6 / peak : 0
        return out.map { Float($0 * gain) }
    }

    static func add(_ note: DemoNote, into out: inout [Double], sampleRate: Double, a4Hz: Double) {
        let f0 = a4Hz * pow(2, Double(note.midi - 69) / 12)
        let startIndex = Int(note.start * sampleRate)
        let releaseAt = note.duration
        let releaseTime = 0.12
        let length = Int((note.duration + releaseTime) * sampleRate)
        guard startIndex < out.count else { return }
        // Higher notes ring for less time, as on a piano.
        let baseDecay = 1.1 + max(0, Double(note.midi - 48)) * 0.045
        let inharmonicity = 0.00025
        var partials: [(w: Double, amp: Double, decay: Double)] = []
        for k in 1...8 {
            let kd = Double(k)
            let f = f0 * kd * sqrt(1 + inharmonicity * kd * kd)
            if f > min(9000, sampleRate * 0.45) { break }
            // Bass notes are mostly heard through their harmonics on a
            // small speaker, so keep those up for low notes.
            let tilt = note.midi < 55 ? 0.9 : 1.4
            let amp = (k == 1 ? 1.0 : 0.7 / pow(kd, tilt))
            partials.append((2 * Double.pi * f / sampleRate, amp, baseDecay * (1 + 0.45 * (kd - 1))))
        }
        let attack = 0.006
        for i in 0..<length {
            let index = startIndex + i
            if index >= out.count { break }
            let t = Double(i) / sampleRate
            var envelope = min(1, t / attack)
            if t > releaseAt { envelope *= max(0, 1 - (t - releaseAt) / releaseTime) }
            var v = 0.0
            for p in partials {
                v += p.amp * exp(-p.decay * t) * sin(p.w * Double(i))
            }
            out[index] += 0.3 * envelope * v
        }
    }
}
