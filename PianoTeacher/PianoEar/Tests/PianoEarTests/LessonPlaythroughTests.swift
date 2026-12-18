import Foundation
import Testing
@testable import PianoEar
import PianoSynth
@testable import PianoLessons

/// End to end: a synthetic "kid" plays each bundled lesson on the synthetic
/// piano, the real analyser and checker listen, and wait mode must reach the
/// end. This is the closest thing to phase 2's acceptance test ("a kid can
/// complete a lesson start to finish") that runs without a piano.
struct LessonPlaythroughTests {
    struct Result { var session: WaitModeSession; var log: [String] }

    /// Plays `lesson` with one step every `gap` seconds. Every note is held
    /// for its written length (a left-hand whole note keeps ringing under
    /// the right hand). `mistakes` maps a step index to a wrong key struck
    /// (and released) just before the right one. `leftHandEarly` makes the
    /// left hand land that many seconds before the right, as kids' hands do.
    static func play(_ lesson: Lesson, gap: Double = 0.75, mistakes: [Int: Int] = [:],
                     leftHandEarly: Double = 0, seed: UInt64 = 7, trace: ClosedRange<Double>? = nil) -> Result {
        let steps = WaitModeSession.steps(for: lesson)
        var stepTime: [Double] = []
        var t = 0.6                                   // let the ear warm up first
        var notes: [SynthNote] = []
        for (i, _) in steps.enumerated() {
            if let wrong = mistakes[i] {
                notes.append(SynthNote(midi: wrong, start: t, velocity: 0.45, release: t + gap * 0.8))
                t += gap * 1.6                        // the kid notices and tries again
            }
            stepTime.append(t)
            t += gap
        }
        let end = t
        // When does the music reach `beat`? (The next step at or after it.)
        func time(atBeat beat: Double) -> Double {
            if let i = steps.firstIndex(where: { $0.beat >= beat - 1e-9 }) { return stepTime[i] }
            return end
        }
        for (i, step) in steps.enumerated() {
            for ei in step.eventIndexes {
                let e = lesson.events[ei]
                let early = e.hand == .left ? leftHandEarly : 0
                // An early hand also lets go early: a key has to come up
                // before the same hand can strike it again.
                let release = time(atBeat: e.beat + e.duration) - early - 0.06
                for m in e.notes {
                    notes.append(SynthNote(midi: m, start: stepTime[i] - early, velocity: e.hand == .left ? 0.35 : 0.4, release: release))
                }
            }
        }
        let duration = t + 0.8
        let audio = PianoSynth.render(notes: notes, duration: duration, seed: seed)

        let analyzer = SpectralAnalyzer(sampleRate: 48000, config: .default, tuning: Tuning())
        let checker = ExpectationChecker(config: .default)
        var session = WaitModeSession(lesson: lesson)
        var log: [String] = []
        checker.expect(session.expected)
        var position = 0
        while position < audio.count && !session.isFinished {
            let n = min(256, audio.count - position)
            let frames = audio.withUnsafeBufferPointer { analyzer.process(UnsafeBufferPointer(rebasing: $0[position..<(position + n)])) }
            position += n
            for frame in frames {
                let sf = checker.detector.process(frame)
                if let trace, trace.contains(frame.time) {
                    let sounding = (36...96).filter { sf.isSounding($0) }.map { Piano.name($0) }.joined(separator: " ")
                    log.append(String(format: "  %.2f %@ strikes [%@] sounding [%@]", frame.time, frame.isOnset ? "*" : " ",
                                      sf.strikes.map { Piano.name($0.midi) }.joined(separator: " "), sounding))
                    if let key = ProcessInfo.processInfo.environment["TRACE_KEY"].flatMap(Int.init) {
                        let k = Piano.index(key), l = Piano.index(key - 12), g = frame.guardPartialDB
                        log.append(String(format: "      %@ sal %.1f above %.1f own %d strict %d snd %d loud %.1f | U h1 %.1f h2 %.1f | L h1 %.1f h2 %.1f h3 %.1f",
                                          Piano.name(key), frame.salienceDB[k], sf.aboveFloorDB[k], frame.isOwnNote[k] ? 1 : 0, frame.strictFundamental[k] ? 1 : 0,
                                          sf.sounding[k] ? 1 : 0, sf.loudestDB, g[0][k], g[1][k], g[0][l], g[1][l], g[2][l])
                                   + " shadow \(checker.detector.isShadowed(key, frame: frame, sounding: sf.sounding)) lowers sounding: \([12, 19, 24].filter { sf.isSounding(key - $0) })")
                    }
                }
                guard let v = checker.process(sf) else { continue }
                let outcome = session.handle(v)
                log.append(String(format: "%.2f %@ -> %@ (matched %@)", frame.time, v.expected.sorted().map { Piano.name($0) }.joined(separator: "+"), "\(outcome)", v.matched.sorted().map { Piano.name($0) }.joined(separator: "+")))
                switch outcome {
                case .advanced, .finished: checker.expect(session.expected)
                case .tryAgain: checker.expect(session.expected)
                case .ignored: break
                }
            }
        }
        return Result(session: session, log: log)
    }

    static func lesson(_ id: String) -> Lesson { LessonLibrary.all.first { $0.id == id } ?? Duets.lesson(id)! }

    @Test(arguments: LessonLibrary.all.map(\.id))
    func cleanPlaythroughEarnsThreeStars(_ id: String) {
        let lesson = Self.lesson(id)
        let r = Self.play(lesson)
        let finished = r.session.isFinished, wrong = r.session.wrongAttempts, stars = r.session.stars
        #expect(finished, "\(lesson.id) stuck at step \(r.session.current) of \(r.session.steps.count)\n\(r.log.suffix(6).joined(separator: "\n"))")
        #expect(wrong == 0, "\(lesson.id): false wrong flags\n\(r.log.joined(separator: "\n"))")
        #expect(stars == 3)
    }

    /// Hands together the way kids really play: the left hand lands a
    /// quarter of a second before the right.
    @Test(arguments: LessonLibrary.all.filter { $0.hands == .both }.map(\.id))
    func sloppyHandsStillFinish(_ id: String) {
        let lesson = Self.lesson(id)
        let r = Self.play(lesson, leftHandEarly: 0.25)
        let finished = r.session.isFinished, wrong = r.session.wrongAttempts
        #expect(finished, "\(lesson.id) stuck at step \(r.session.current) of \(r.session.steps.count)\n\(r.log.suffix(6).joined(separator: "\n"))")
        #expect(wrong == 0, "\(lesson.id): false wrong flags\n\(r.log.joined(separator: "\n"))")
    }

    @Test func zTrace() {
        guard let spec = ProcessInfo.processInfo.environment["TRACE_LESSON"] else { return }
        let parts = spec.split(separator: ",").map(String.init)
        let r = Self.play(Self.lesson(parts[0]), mistakes: parts[0].hasPrefix("03") && parts.count > 4 ? [2: 69] : [:],
                          leftHandEarly: Double(parts[1])!, trace: Double(parts[2])!...Double(parts[3])!)
        print(r.log.joined(separator: "\n"))
    }

    @Test func aWrongNoteIsFlaggedThenTheLessonContinues() {
        let lesson = LessonLibrary.bundled().first { $0.id == "03-five-finger-walk" }!
        // Step 2 expects E4; the kid hits A4 first (clearly not a harmonic of E4).
        let r = Self.play(lesson, mistakes: [2: 69])
        let finished = r.session.isFinished, wrong = r.session.wrongAttempts, stars = r.session.stars
        #expect(finished, "\(r.log.joined(separator: "\n"))")
        #expect(wrong == 1, "\(r.log.joined(separator: "\n"))")
        #expect(stars == 3)   // 9 of 10 steps clean = 90%
    }
}
