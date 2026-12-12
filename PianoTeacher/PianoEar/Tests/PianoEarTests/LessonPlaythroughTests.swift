import Foundation
import Testing
import PianoEar
import PianoSynth
@testable import PianoLessons

/// End to end: a synthetic "kid" plays each bundled lesson on the synthetic
/// piano, the real analyser and checker listen, and wait mode must reach the
/// end. This is the closest thing to phase 2's acceptance test ("a kid can
/// complete a lesson start to finish") that runs without a piano.
struct LessonPlaythroughTests {
    struct Result { var session: WaitModeSession; var log: [String] }

    /// Plays `lesson` with one step every `gap` seconds. `mistakes` maps a
    /// step index to a wrong key struck (and released) just before the right one.
    static func play(_ lesson: Lesson, gap: Double = 0.75, mistakes: [Int: Int] = [:], seed: UInt64 = 7) -> Result {
        let steps = WaitModeSession.steps(for: lesson)
        var notes: [SynthNote] = []
        var t = 0.6                                   // let the ear warm up first
        for (i, step) in steps.enumerated() {
            if let wrong = mistakes[i] {
                notes.append(SynthNote(midi: wrong, start: t, velocity: 0.45, release: t + gap * 0.8))
                t += gap * 1.6                        // the kid notices and tries again
            }
            for m in step.notes { notes.append(SynthNote(midi: m, start: t, velocity: 0.4, release: t + gap * 0.9)) }
            t += gap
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
                guard let v = checker.process(frame) else { continue }
                let outcome = session.handle(v)
                log.append(String(format: "%.2f %@ -> %@", frame.time, v.expected.sorted().map { Piano.name($0) }.joined(separator: "+"), "\(outcome)"))
                switch outcome {
                case .advanced, .finished: checker.expect(session.expected)
                case .tryAgain: checker.expect(session.expected)
                case .ignored: break
                }
            }
        }
        return Result(session: session, log: log)
    }

    @Test(arguments: LessonLibrary.bundled())
    func cleanPlaythroughEarnsThreeStars(_ lesson: Lesson) {
        let r = Self.play(lesson)
        #expect(r.session.isFinished, "\(lesson.id) stuck at step \(r.session.current) of \(r.session.steps.count)\n\(r.log.suffix(6).joined(separator: "\n"))")
        #expect(r.session.wrongAttempts == 0, "\(lesson.id): false wrong flags\n\(r.log.joined(separator: "\n"))")
        #expect(r.session.stars == 3)
    }

    @Test func aWrongNoteIsFlaggedThenTheLessonContinues() {
        let lesson = LessonLibrary.bundled().first { $0.id == "03-five-finger-walk" }!
        // Step 2 expects E4; the kid hits A4 first (clearly not a harmonic of E4).
        let r = Self.play(lesson, mistakes: [2: 69])
        #expect(r.session.isFinished, "\(r.log.joined(separator: "\n"))")
        #expect(r.session.wrongAttempts == 1, "\(r.log.joined(separator: "\n"))")
        #expect(r.session.stars == 3)   // 9 of 10 steps clean = 90%
    }
}
