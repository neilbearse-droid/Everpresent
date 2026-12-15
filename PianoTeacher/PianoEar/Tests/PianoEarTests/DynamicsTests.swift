import Testing
import PianoEar
import PianoSynth
@testable import PianoLessons

@Suite struct DynamicsTests {
    /// Plays the targets at the given velocities and returns the loudness the
    /// ear measured for each, the way the app does: the strike of the
    /// expected note nearest each verdict.
    static func levels(_ targets: [Dynamics.Target], velocities: [Double]) -> [Float] {
        var notes: [SynthNote] = []
        var t = 0.4
        for (target, v) in zip(targets, velocities) {
            for m in target.notes { notes.append(SynthNote(midi: m, start: t, velocity: v, release: t + 0.55)) }
            t += 0.8
        }
        let audio = PianoSynth.render(notes: notes, duration: t + 0.6, seed: 7)
        let analyzer = SpectralAnalyzer(sampleRate: 48000, config: .default, tuning: Tuning())
        let checker = ExpectationChecker(config: .default)
        var index = 0
        checker.expect(Set(targets[0].notes))
        var meter = PeakMeter()
        var out: [Float] = []
        var position = 0
        while position < audio.count && (index < targets.count || meter.isWatching) {
            let n = min(256, audio.count - position)
            let frames = audio.withUnsafeBufferPointer { analyzer.process(UnsafeBufferPointer(rebasing: $0[position..<(position + n)])) }
            position += n
            for frame in frames {
                let sf = checker.detector.process(frame)
                if let r = meter.process(sf) { out.append(r.peakDB) }
                guard let v = checker.process(sf), v.missing.isEmpty, index < targets.count else { continue }
                meter.start(keys: v.matched, onsetTime: v.onsetTime)
                index += 1
                if index < targets.count { checker.expect(Set(targets[index].notes)) }
            }
        }
        return out
    }

    @Test func softAndLoudAreTellApart() throws {
        let range = Dynamics.challenge("dyn-range")!
        let levels = Self.levels(range.targets, velocities: [0.12, 0.1, 0.14, 0.75, 0.8, 0.7])
        #expect(levels.count == 6)
        let r = try #require(Dynamics.range(soft: Array(levels.prefix(3)), loud: Array(levels.suffix(3))))
        print("DYN range soft \(r.soft) loud \(r.loud)")
        #expect(r.isUsable)
    }

    @Test(arguments: ["dyn-whisper-giant", "dyn-echo", "dyn-surprise", "dyn-ode"])
    func followingTheMarkingsEarnsThreeStars(_ id: String) throws {
        let c = try #require(Dynamics.challenge(id))
        let range = Dynamics.Range(soft: Self.levels([.init([60], .p)], velocities: [0.12])[0],
                                   loud: Self.levels([.init([60], .f)], velocities: [0.78])[0])
        let velocity: (Dynamics.Level?) -> Double = { ($0?.isSoft ?? true) ? 0.16 : 0.8 }
        let good = Self.levels(c.targets, velocities: c.targets.map { velocity($0.level) })
        #expect(good.count == c.targets.count)
        #expect(Dynamics.judge(c, levels: good, range: range).stars == 3)
        // All at one medium strength: not three stars.
        let flat = Self.levels(c.targets, velocities: c.targets.map { _ in 0.35 })
        #expect(Dynamics.judge(c, levels: flat, range: range).stars < 3)
        #expect(Dynamics.lesson(c).problems().isEmpty)
    }

    @Test func crescendoAndDiminuendo() throws {
        let range = Dynamics.Range(soft: Self.levels([.init([60], .p)], velocities: [0.1])[0],
                                   loud: Self.levels([.init([60], .f)], velocities: [0.85])[0])
        let up = try #require(Dynamics.challenge("dyn-cresc"))
        let rising = Self.levels(up.targets, velocities: [0.1, 0.2, 0.35, 0.55, 0.85])
        #expect(Dynamics.judge(up, levels: rising, range: range).stars == 3)
        #expect(Dynamics.judge(up, levels: rising.reversed(), range: range).stars == 0)
        let down = try #require(Dynamics.challenge("dyn-dim"))
        let falling = Self.levels(down.targets, velocities: [0.85, 0.55, 0.35, 0.2, 0.1])
        #expect(Dynamics.judge(down, levels: falling, range: range).stars == 3)
    }

    @Test func markingsAreLaidOut() {
        let layout = ScoreLayout(lesson: Dynamics.lesson(Dynamics.challenge("dyn-echo")!))
        #expect(layout.dynamics.map(\.text) == ["f", "p", "f", "p"])
    }
}

