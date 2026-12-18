import Foundation
import PianoEar
import PianoSynth

/// One thing the checker is asked to listen for during a trial.
public struct Step: Sendable {
    /// What the "lesson" expects.
    public var expected: Set<Int>
    /// What was actually played during this step (for wrong-note scoring).
    public var played: Set<Int>
    /// When `expect` is called (seconds into the clip).
    public var expectAt: Double
    /// Listening stops at this time.
    public var deadline: Double
    /// How many correct verdicts are legitimate (strikes of exactly the
    /// expected notes). 0 for a negative step, where any correct verdict is
    /// a false accept.
    public var required: Int
    /// When the strikes happened, for latency (may be empty for real clips).
    public var strikeTimes: [Double]

    public init(expected: Set<Int>, played: Set<Int>, expectAt: Double, deadline: Double,
                required: Int, strikeTimes: [Double] = []) {
        self.expected = expected; self.played = played; self.expectAt = expectAt
        self.deadline = deadline; self.required = required; self.strikeTimes = strikeTimes
    }
}

/// A clip plus the sequence of expectations to run against it, the way
/// wait mode would.
public struct Trial: Sendable {
    public var name: String
    public var category: String
    public var audio: Audio
    public var tuning: Tuning
    public var steps: [Step]
}

/// Shared audio for several trials (one rendered clip, several expectations).
public final class Audio: Sendable {
    public let samples: [Float]
    public let sampleRate: Double
    public init(samples: [Float], sampleRate: Double) { self.samples = samples; self.sampleRate = sampleRate }
}

// MARK: - Synthetic fixtures

public enum SyntheticFixtures {
    static let leadIn = 0.5

    /// Builds every synthetic trial. Deterministic.
    public static func all(sampleRate: Double = 48000) -> [Trial] {
        var trials: [Trial] = []
        trials += singles(sampleRate: sampleRate)
        trials += intervals(sampleRate: sampleRate)
        trials += triads(sampleRate: sampleRate)
        trials += handsTogether(sampleRate: sampleRate)
        trials += repeated(sampleRate: sampleRate)
        trials += soft(sampleRate: sampleRate)
        trials += pedal(sampleRate: sampleRate)
        trials += silence(sampleRate: sampleRate)
        trials += voices(sampleRate: sampleRate)
        trials += outOfTune(sampleRate: sampleRate)
        return trials
    }

    static func piano(_ rng: inout SeededRandom) -> SynthPiano {
        var p = SynthPiano()
        p.a4Hz = rng.uniform(434...446)
        return p
    }

    /// The tuning a calibration would report: the true one within about a cent.
    static func calibrated(_ p: SynthPiano, _ rng: inout SeededRandom) -> Tuning {
        Tuning(a4Hz: p.a4Hz * pow(2, rng.uniform(-1...1) / 1200))
    }

    /// Every key C2...C7 at three dynamics, plus negative checks on the same
    /// audio: neighbours, octaves, twelfth, and an interval with a note missing.
    static func singles(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        let dynamics: [(String, Double)] = [("soft", 0.15), ("medium", 0.4), ("loud", 0.85)]
        for midi in 36...96 {
            for (di, (dname, vel)) in dynamics.enumerated() {
                var rng = SeededRandom(seed: UInt64(midi * 10 + di))
                let p = piano(&rng)
                let samples = PianoSynth.render(notes: [SynthNote(midi: midi, start: leadIn, velocity: vel)],
                                                duration: 1.4, sampleRate: sampleRate, piano: p, seed: rng.next())
                let audio = Audio(samples: samples, sampleRate: sampleRate)
                let tuning = calibrated(p, &rng)
                let name = "\(Piano.name(midi)) \(dname)"
                func step(_ expected: Set<Int>, required: Int) -> [Step] {
                    [Step(expected: expected, played: [midi], expectAt: 0.2, deadline: 1.4, required: required, strikeTimes: [leadIn])]
                }
                trials.append(Trial(name: name, category: "single", audio: audio, tuning: tuning, steps: step([midi], required: 1)))
                // Negatives on the same audio (on medium only, to keep the run short).
                guard di == 1 else { continue }
                for n in [midi - 1, midi + 1] where (36...96).contains(n) {
                    trials.append(Trial(name: "\(name) heard as \(Piano.name(n))", category: "neg: neighbour", audio: audio, tuning: tuning, steps: step([n], required: 0)))
                }
                for n in [midi - 12, midi + 12, midi + 19] where (36...96).contains(n) {
                    trials.append(Trial(name: "\(name) heard as \(Piano.name(n))", category: "neg: octave/12th", audio: audio, tuning: tuning, steps: step([n], required: 0)))
                }
                for n in [midi + 12, midi + 19] where n <= 96 {
                    trials.append(Trial(name: "\(name) heard as +\(Piano.name(n)) pair", category: "neg: octave pair, one played", audio: audio, tuning: tuning, steps: step([midi, n], required: 0)))
                }
                if midi + 4 <= 96 {
                    trials.append(Trial(name: "\(name) heard as +maj3 dyad", category: "neg: half a dyad", audio: audio, tuning: tuning, steps: step([midi, midi + 4], required: 0)))
                }
            }
        }
        return trials
    }

    static func intervals(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        for i in 0..<144 {
            var rng = SeededRandom(seed: 10_000 + UInt64(i))
            let interval = i % 12 + 1
            let low = Int(rng.uniform(48...Double(84 - interval)))
            let high = low + interval
            let p = piano(&rng)
            let t1 = leadIn, t2 = leadIn + rng.uniform(0...0.03)
            let notes = [SynthNote(midi: low, start: t1, velocity: rng.uniform(0.25...0.7)),
                         SynthNote(midi: high, start: t2, velocity: rng.uniform(0.25...0.7))]
            let audio = Audio(samples: PianoSynth.render(notes: notes, duration: 1.4, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            trials.append(Trial(name: "\(Piano.name(low))+\(Piano.name(high))", category: "interval", audio: audio,
                                tuning: calibrated(p, &rng),
                                steps: [Step(expected: [low, high], played: [low, high], expectAt: 0.2, deadline: 1.4, required: 1, strikeTimes: [max(t1, t2)])]))
        }
        return trials
    }

    static func triads(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        for i in 0..<90 {
            var rng = SeededRandom(seed: 20_000 + UInt64(i))
            let root = Int(rng.uniform(48...72))
            let minor = i % 2 == 1
            var chord = [root, root + (minor ? 3 : 4), root + 7]
            for _ in 0..<(i / 2 % 3) { chord = Array(chord.dropFirst()) + [chord[0] + 12] }   // inversions
            let p = piano(&rng)
            var times: [Double] = []
            let notes = chord.map { m -> SynthNote in
                let t = leadIn + rng.uniform(0...0.03)
                times.append(t)
                return SynthNote(midi: m, start: t, velocity: rng.uniform(0.3...0.7))
            }
            let audio = Audio(samples: PianoSynth.render(notes: notes, duration: 1.4, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            trials.append(Trial(name: chord.map { Piano.name($0) }.joined(separator: "+"), category: "triad", audio: audio,
                                tuning: calibrated(p, &rng),
                                steps: [Step(expected: Set(chord), played: Set(chord), expectAt: 0.2, deadline: 1.4, required: 1, strikeTimes: [times.max()!])]))
        }
        return trials
    }

    /// Phase 3: both hands. A left-hand note or open fifth in the bass, a
    /// right-hand note, interval or triad on top. Some are struck together
    /// (within 30 ms), some "staggered" the way a kid's hands land (150 to
    /// 600 ms apart, the first hand still held). Negatives on the same audio:
    /// expecting a note that was not played, and a triad with a note missing.
    static func handsTogether(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        for i in 0..<120 {
            var rng = SeededRandom(seed: 30_000 + UInt64(i))
            let p = piano(&rng)
            // Left hand: C2 to G3, sometimes with a fifth above.
            let lhRoot = Int(rng.uniform(36...55))
            var lh = [lhRoot]
            if i % 3 == 0 { lh.append(lhRoot + 7) }
            // Right hand: C4 to G5; one note, a third/sixth, or a triad.
            let rhRoot = Int(rng.uniform(60...79))
            var rh: [Int]
            switch i % 4 {
            case 0: rh = [rhRoot]
            case 1: rh = [rhRoot, rhRoot + (i % 8 < 4 ? 4 : 3)]
            case 2: rh = [rhRoot, rhRoot + 9]
            default: rh = [rhRoot, rhRoot + 4, rhRoot + 7]
            }
            let staggered = i % 2 == 1
            let lhFirst = i % 4 < 2
            let gap = staggered ? rng.uniform(0.15...0.6) : rng.uniform(0...0.03)
            let tLH = leadIn + (lhFirst ? 0 : gap)
            let tRH = leadIn + (lhFirst ? gap : 0)
            var times: [Double] = []
            var notes: [SynthNote] = []
            for m in lh { let t = tLH + rng.uniform(0...0.015); times.append(t); notes.append(SynthNote(midi: m, start: t, velocity: rng.uniform(0.3...0.6))) }
            for m in rh { let t = tRH + rng.uniform(0...0.015); times.append(t); notes.append(SynthNote(midi: m, start: t, velocity: rng.uniform(0.3...0.7))) }
            let duration = 2.0
            let audio = Audio(samples: PianoSynth.render(notes: notes, duration: duration, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            let tuning = calibrated(p, &rng)
            let all = Set(lh + rh)
            let name = lh.map { Piano.name($0) }.joined(separator: "+") + " | " + rh.map { Piano.name($0) }.joined(separator: "+")
                + (staggered ? String(format: " (%d ms apart)", Int(gap * 1000)) : "")
            trials.append(Trial(name: name, category: staggered ? "hands staggered" : "hands together", audio: audio, tuning: tuning,
                                steps: [Step(expected: all, played: all, expectAt: 0.2, deadline: duration, required: 1, strikeTimes: [times.max()!])]))
            // Negative: one more right-hand note that was never played
            // (a step away from the top note, so not a harmonic).
            let extra = rh.max()! + 2
            if !all.contains(extra) {
                trials.append(Trial(name: name + " heard with +\(Piano.name(extra))", category: "neg: chord + unplayed note", audio: audio, tuning: tuning,
                                    steps: [Step(expected: all.union([extra]), played: all, expectAt: 0.2, deadline: duration, required: 0)]))
            }
        }
        // Triads with one note left out, expecting the full triad.
        for i in 0..<45 {
            var rng = SeededRandom(seed: 40_000 + UInt64(i))
            let p = piano(&rng)
            let root = Int(rng.uniform(48...72))
            let chord = [root, root + (i % 2 == 0 ? 4 : 3), root + 7]
            let dropped = chord[i % 3]
            let played = chord.filter { $0 != dropped }
            let notes = played.map { SynthNote(midi: $0, start: leadIn + rng.uniform(0...0.03), velocity: rng.uniform(0.3...0.7)) }
            let audio = Audio(samples: PianoSynth.render(notes: notes, duration: 1.4, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            trials.append(Trial(name: chord.map { Piano.name($0) }.joined(separator: "+") + " without \(Piano.name(dropped))",
                                category: "neg: triad missing a note", audio: audio, tuning: calibrated(p, &rng),
                                steps: [Step(expected: Set(chord), played: Set(played), expectAt: 0.2, deadline: 1.4, required: 0)]))
        }
        return trials
    }

    /// The same key three times; exactly three correct verdicts are allowed.
    static func repeated(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        for i in 0..<40 {
            var rng = SeededRandom(seed: 30_000 + UInt64(i))
            let midi = Int(rng.uniform(48...84))
            let gap = rng.uniform(0.3...0.5)
            let legato = i % 2 == 0      // half the time the key is held until just before the next strike
            let p = piano(&rng)
            let starts = (0..<3).map { leadIn + Double($0) * gap }
            let notes = starts.map { SynthNote(midi: midi, start: $0, velocity: rng.uniform(0.3...0.6),
                                               release: $0 + (legato ? gap - 0.02 : gap * 0.6)) }
            let end = starts.last! + 0.8
            let audio = Audio(samples: PianoSynth.render(notes: notes, duration: end, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            trials.append(Trial(name: "\(Piano.name(midi)) x3 every \(Int(gap * 1000)) ms", category: "repeated", audio: audio,
                                tuning: calibrated(p, &rng),
                                steps: [Step(expected: [midi], played: [midi], expectAt: 0.2, deadline: end, required: 3, strikeTimes: starts)]))
        }
        return trials
    }

    static func soft(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        for midi in stride(from: 48, through: 84, by: 2) {
            var rng = SeededRandom(seed: 40_000 + UInt64(midi))
            let p = piano(&rng)
            let audio = Audio(samples: PianoSynth.render(notes: [SynthNote(midi: midi, start: leadIn, velocity: 0.07)], duration: 1.3, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            trials.append(Trial(name: "\(Piano.name(midi)) pianissimo", category: "soft", audio: audio, tuning: calibrated(p, &rng),
                                steps: [Step(expected: [midi], played: [midi], expectAt: 0.2, deadline: 1.3, required: 1, strikeTimes: [leadIn])]))
        }
        return trials
    }

    /// A melody with the pedal down: every note keeps ringing. Ends with a
    /// negative step asking for the first note again without striking it.
    static func pedal(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        let scale = [60, 62, 64, 65, 67, 69, 71, 72, 74, 76]
        for i in 0..<30 {
            var rng = SeededRandom(seed: 50_000 + UInt64(i))
            var p = piano(&rng)
            p.pedal = true
            let transpose = [-12, 0, 0, 12][i % 4]
            var melody: [Int] = []
            while melody.count < 4 {
                let m = scale[Int(rng.uniform(0...9.99))] + transpose
                if melody.last != m && !melody.contains(m) { melody.append(m) }
            }
            let gap = 0.5
            let starts = melody.indices.map { leadIn + Double($0) * gap }
            let notes = zip(melody, starts).map { SynthNote(midi: $0, start: $1, velocity: rng.uniform(0.3...0.6)) }
            let end = starts.last! + 0.5 + 0.6
            let audio = Audio(samples: PianoSynth.render(notes: notes, duration: end, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            var steps: [Step] = []
            for (j, m) in melody.enumerated() {
                let from = j == 0 ? 0.2 : starts[j] - 0.15
                steps.append(Step(expected: [m], played: [m], expectAt: from, deadline: starts[j] + 0.35, required: 1, strikeTimes: [starts[j]]))
            }
            steps.append(Step(expected: [melody[0]], played: [], expectAt: starts.last! + 0.5, deadline: end, required: 0))
            trials.append(Trial(name: "pedal " + melody.map { Piano.name($0) }.joined(separator: " "), category: "pedal", audio: audio,
                                tuning: calibrated(p, &rng), steps: steps))
        }
        return trials
    }

    /// People talking and singing near the iPad. Alone, any verdict is a
    /// false accept (the expected key sits right in the voice's range, the
    /// worst case). Under a piano note, the note must still be heard.
    static func voices(sampleRate: Double) -> [Trial] {
        var trials: [Trial] = []
        let kinds: [(String, Double)] = [("man", 110), ("woman", 210), ("child", 280), ("child", 340)]
        var serial: UInt64 = 0
        for (kname, hz) in kinds {
            for style in [SynthVoice.Style.speech, .singing] {
                for level in [-32.0, -22, -14] {
                    serial += 1
                    var rng = SeededRandom(seed: 70_000 + serial)
                    let p = piano(&rng)
                    let room = PianoSynth.render(notes: [], duration: 4, sampleRate: sampleRate, piano: p, seed: rng.next())
                    let voice = VoiceSynth.render(SynthVoice(style: style, baseHz: hz, levelDBFS: level), start: 0.6, duration: 3.2,
                                                  total: 4, sampleRate: sampleRate, seed: rng.next())
                    let audio = Audio(samples: zip(room, voice).map { $0 + $1 }, sampleRate: sampleRate)
                    let tuning = calibrated(p, &rng)
                    let centre = Int((69 + 12 * log2(hz * 440 / p.a4Hz / 440)).rounded())
                    let label = "\(kname) \(style == .speech ? "talking" : "singing") at \(Int(level)) dBFS"
                    for target in [centre - 3, centre, centre + 2, centre + 5, centre + 12] where (36...96).contains(target) {
                        trials.append(Trial(name: "\(label), expecting \(Piano.name(target))", category: "neg: voice", audio: audio, tuning: tuning,
                                            steps: [Step(expected: [target], played: [], expectAt: 0.3, deadline: 4, required: 0)]))
                    }
                }
            }
        }
        // A piano note while someone talks in the room.
        for i in 0..<48 {
            var rng = SeededRandom(seed: 80_000 + UInt64(i))
            let p = piano(&rng)
            let midi = Int(rng.uniform(48...84))
            let hz = [110.0, 210, 280, 340][i % 4]
            let level = [-34.0, -28, -22][i % 3]
            let vel = [0.25, 0.4, 0.7][(i / 3) % 3]
            let strike = rng.uniform(0.9...1.6)
            let piano = PianoSynth.render(notes: [SynthNote(midi: midi, start: strike, velocity: vel)], duration: 3, sampleRate: sampleRate, piano: p, seed: rng.next())
            let voice = VoiceSynth.render(SynthVoice(style: i % 6 == 5 ? .singing : .speech, baseHz: hz, levelDBFS: level), start: 0.4, duration: 2.4,
                                          total: 3, sampleRate: sampleRate, seed: rng.next())
            let audio = Audio(samples: zip(piano, voice).map { $0 + $1 }, sampleRate: sampleRate)
            trials.append(Trial(name: "\(Piano.name(midi)) v\(vel) with talking at \(Int(level)) dBFS (\(Int(hz)) Hz)", category: "piano + talking",
                                audio: audio, tuning: calibrated(p, &rng),
                                steps: [Step(expected: [midi], played: [midi], expectAt: 0.3, deadline: 3, required: 1, strikeTimes: [strike])]))
        }
        return trials
    }

    /// A neglected piano: each key off by its own amount (calibration only
    /// fixes the A). Real notes must still count, voice gate or not.
    static func outOfTune(sampleRate: Double) -> [Trial] {
        (0..<40).map { i in
            var rng = SeededRandom(seed: 90_000 + UInt64(i))
            var p = piano(&rng)
            p.noteDetuneCents = 14
            let midi = Int(rng.uniform(43...84))
            let samples = PianoSynth.render(notes: [SynthNote(midi: midi, start: leadIn, velocity: [0.25, 0.45, 0.7][i % 3])],
                                            duration: 1.4, sampleRate: sampleRate, piano: p, seed: rng.next())
            return Trial(name: "\(Piano.name(midi)) on an out-of-tune piano", category: "out of tune", audio: Audio(samples: samples, sampleRate: sampleRate),
                         tuning: calibrated(p, &rng),
                         steps: [Step(expected: [midi], played: [midi], expectAt: 0.2, deadline: 1.4, required: 1, strikeTimes: [leadIn])])
        }
    }

    /// Room noise only. Any verdict is a false accept.
    static func silence(sampleRate: Double) -> [Trial] {
        (0..<20).map { i in
            var rng = SeededRandom(seed: 60_000 + UInt64(i))
            var p = piano(&rng)
            p.noiseDBFS = rng.uniform(-70 ... -55)
            p.humDBFS = rng.uniform(-90 ... -65)
            let audio = Audio(samples: PianoSynth.render(notes: [], duration: 2, sampleRate: sampleRate, piano: p, seed: rng.next()), sampleRate: sampleRate)
            let target = Int(rng.uniform(40...84))
            return Trial(name: "noise only, expecting \(Piano.name(target))", category: "neg: silence", audio: audio, tuning: calibrated(p, &rng),
                         steps: [Step(expected: [target], played: [], expectAt: 0.2, deadline: 2, required: 0)])
        }
    }
}

// MARK: - Real fixtures recorded with EarLab

public enum RealFixtures {
    /// Loads every `*.wav` with a `*.json` label under `directory` (recursively).
    /// Single-note clips also get negative trials (neighbours and octaves).
    public static func load(from directory: URL) -> [Trial] {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var trials: [Trial] = []
        let files = walker.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.path < $1.path }
        for wav in files {
            let labelURL = wav.deletingPathExtension().appendingPathExtension("json")
            guard let data = try? Data(contentsOf: labelURL),
                  let label = try? JSONDecoder().decode(FixtureLabel.self, from: data),
                  let (samples, rate) = try? WAVFile.read(wav) else {
                FileHandle.standardError.write(Data("skipping \(wav.lastPathComponent): missing or bad label\n".utf8))
                continue
            }
            let audio = Audio(samples: samples, sampleRate: rate)
            let end = Double(samples.count) / rate
            let tuning = Tuning(a4Hz: label.a4Hz ?? 440)
            let notes = Set(label.notes)
            let name = "real/" + wav.deletingPathExtension().lastPathComponent
            let category = label.category == "silence" ? "neg: silence" : label.category
            trials.append(Trial(name: name, category: "real " + category, audio: audio, tuning: tuning,
                                steps: [Step(expected: notes.isEmpty ? [60] : notes, played: notes, expectAt: 0.2, deadline: end,
                                             required: notes.isEmpty ? 0 : label.strikes)]))
            if label.notes.count == 1, let m = label.notes.first {
                for n in [m - 1, m + 1, m - 12, m + 12] where (36...96).contains(n) {
                    let cat = abs(n - m) == 1 ? "real neg: neighbour" : "real neg: octave"
                    trials.append(Trial(name: "\(name) heard as \(Piano.name(n))", category: cat, audio: audio, tuning: tuning,
                                        steps: [Step(expected: [n], played: notes, expectAt: 0.2, deadline: end, required: 0)]))
                }
            }
        }
        return trials
    }
}
