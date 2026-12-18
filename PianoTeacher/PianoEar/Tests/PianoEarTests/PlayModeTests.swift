import Foundation
import Testing
@testable import PianoEar
import PianoSynth
@testable import PianoLessons

/// Phase 4: Play mode (timed), the latency tap-along and practice stats.
struct PlayModeTests {
    // MARK: Pure logic

    static func verdict(_ expected: Set<Int>, ok: Bool = true, wrong: Set<Int> = []) -> Verdict {
        Verdict(expected: expected, matched: ok ? expected : [], missing: ok ? [] : expected,
                wrong: wrong, onsetTime: 0, decidedAt: 0)
    }

    @Test func judgesOnTimeEarlyLateTooEarlyAndMissed() {
        let lesson = LessonTests.tiny()            // C4 D4 (rest) E4 at 80 bpm, 4/4
        var s = PlayModeSession(lesson: lesson)
        #expect(s.secondsPerBeat == 0.75)
        #expect(s.leadIn == 3.0)                   // one bar of count-in
        #expect(s.expected == [60])

        // C4 is due at 3.0: 20 ms late is on time.
        #expect(s.handle(Self.verdict([60]), onset: 3.02) == .judged(step: 0, .onTime))
        // D4 due at 3.75. Most of a beat early: not counted, keep listening.
        #expect(s.handle(Self.verdict([62]), onset: 3.1) == .tooEarly(step: 1))
        // A wrong note is noted but does not move on.
        #expect(s.handle(Self.verdict([62], ok: false, wrong: [65]), onset: 3.7) == .wrong(heard: [65]))
        #expect(s.wrongNotes == 1)
        #expect(s.handle(Self.verdict([62]), onset: 3.6) == .judged(step: 1, .early))
        // A stale verdict for D4 is ignored now that E4 is next.
        #expect(s.handle(Self.verdict([62]), onset: 3.9) == .ignored)
        // E4 (beat 2.5, due at 4.875) never comes. It stays open for half a
        // beat (the last note has no neighbour after it), plus the ear's
        // verdict grace.
        #expect(s.tick(5.3).isEmpty)
        #expect(s.tick(5.5) == [2])
        #expect(s.isFinished)
        #expect(s.count(.onTime) == 1 && s.count(.early) == 1 && s.count(.missed) == 1)
        #expect(abs(s.score - 1.7 / 3) < 1e-9)
        #expect(s.stars == 1)
        #expect(abs(s.accuracy - 2.0 / 3) < 1e-9)
    }

    @Test func slowerTempoStretchesTheClock() {
        let s = PlayModeSession(lesson: LessonTests.tiny(), tempoScale: 0.5)
        #expect(s.secondsPerBeat == 1.5)
        #expect(s.time(ofStep: 1) == 6 + 1.5)
        #expect(abs(s.beat(at: s.time(atBeat: 2.5)) - 2.5) < 1e-9)
    }

    @Test func scoreScrollsThroughEveryNote() {
        let lesson = LessonPlaythroughTests.lesson("06-ode-to-joy")
        let layout = ScoreLayout(lesson: lesson)
        for (i, e) in lesson.events.enumerated() where !e.isRest {
            #expect(abs(layout.x(atBeat: e.beat) - layout.eventX[i]!) < 1e-9)
        }
        // Always moving forwards, including the count-in and past the end.
        let xs = stride(from: -4.0, through: lesson.lengthInBeats + 2, by: 0.25).map(layout.x(atBeat:))
        #expect(zip(xs, xs.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func latencyEstimateIgnoresStrayTaps() {
        let beats = (0..<8).map { 1.0 + Double($0) * 0.75 }
        var onsets = beats.map { $0 + 0.04 }
        onsets[3] += 0.2                  // one sloppy tap
        onsets.append(9.9)                // and one nowhere near a beat
        let est = LatencyEstimator.estimate(onsets: onsets, beats: beats)
        #expect(est != nil && abs(est! - 0.04) < 1e-9)
        #expect(LatencyEstimator.estimate(onsets: [1.0, 2.0], beats: beats) == nil)
    }

    @Test func streaksAndMinutes() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Toronto")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 9))!
        func day(_ back: Int, _ hour: Int = 17) -> Date {
            cal.date(byAdding: .day, value: -back, to: cal.date(bySettingHour: hour, minute: 0, second: 0, of: today)!)!
        }
        // Yesterday, the day before (two short stints), and 3 days ago; not today.
        // 4 days ago only 30 s, which does not count.
        let entries: [(date: Date, seconds: Double)] = [
            (day(1), 300), (day(2), 40), (day(2, 19), 40), (day(3), 600), (day(4), 30), (day(6), 900),
        ]
        let byDay = PracticeStats.secondsByDay(entries, calendar: cal)
        #expect(PracticeStats.streak(byDay, today: today, calendar: cal) == 3)
        // Practise today and the streak grows.
        var withToday = byDay
        withToday[cal.startOfDay(for: today)] = 120
        #expect(PracticeStats.streak(withToday, today: today, calendar: cal) == 4)
        // Nothing yesterday or today: no streak.
        let later = cal.date(byAdding: .day, value: 2, to: today)!
        #expect(PracticeStats.streak(byDay, today: later, calendar: cal) == 0)

        let recent = PracticeStats.recentMinutes(byDay, days: 28, today: today, calendar: cal)
        #expect(recent.count == 28)
        #expect(recent.last!.day == cal.startOfDay(for: today))
        #expect(recent[26].minutes == 5)
        let total: Double = recent.map(\.minutes).reduce(0, +)
        let logged: Double = 1910.0 / 60
        #expect(abs(total - logged) < 1e-9)
    }

    // MARK: End to end on the synthetic piano

    /// What the ear reports for a synthetic run.
    struct Run { var session: PlayModeSession; var onsets: [Double]; var log: [String] }

    /// Listens to `audio` through the real analyser and checker, driving a
    /// Play session. The audio clock is the song clock (0 = count-in starts),
    /// less `latency`.
    static func listen(_ audio: [Float], session start: PlayModeSession, latency: Double) -> Run {
        let analyzer = SpectralAnalyzer(sampleRate: 48000, config: .default, tuning: Tuning())
        let checker = ExpectationChecker(config: .default)
        var session = start
        var onsets: [Double] = []
        var log: [String] = []
        checker.expect(session.expected)
        var position = 0
        while position < audio.count && !session.isFinished {
            let n = min(256, audio.count - position)
            let frames = audio.withUnsafeBufferPointer { analyzer.process(UnsafeBufferPointer(rebasing: $0[position..<(position + n)])) }
            position += n
            for frame in frames {
                let sf = checker.detector.process(frame)
                if let v = checker.process(sf) {
                    let onset = v.onsetTime - latency
                    let event = session.handle(v, onset: onset)
                    if case .judged = event { onsets.append(v.onsetTime) }
                    log.append(String(format: "%.3f %@ -> %@", onset, v.expected.sorted().map { Piano.name($0) }.joined(separator: "+"), "\(event)"))
                    if event != .ignored { checker.expect(session.expected) }
                }
                if !session.tick(frame.time - latency).isEmpty {
                    log.append(String(format: "%.3f missed", frame.time - latency))
                    checker.expect(session.expected)
                }
            }
        }
        return Run(session: session, onsets: onsets, log: log)
    }

    /// A synthetic kid plays `lesson` in time: each step `offset` seconds
    /// from its beat plus up to `jitter` either way, skipping `skip` steps.
    static func perform(_ lesson: Lesson, tempoScale: Double = 1, offset: Double = 0, jitter: Double = 0.03,
                        skip: Set<Int> = [], seed: UInt64 = 11) -> (audio: [Float], session: PlayModeSession) {
        let session = PlayModeSession(lesson: lesson, tempoScale: tempoScale)
        var rng = SeededRandom(seed: seed)
        var notes: [SynthNote] = []
        for (i, step) in session.steps.enumerated() where !skip.contains(i) {
            let t = session.time(ofStep: i) + offset + Double.random(in: -1...1, using: &rng) * jitter
            for ei in step.eventIndexes {
                let e = lesson.events[ei]
                let release = session.time(atBeat: e.beat + e.duration) + offset - 0.06
                for m in e.notes {
                    notes.append(SynthNote(midi: m, start: t, velocity: e.hand == .left ? 0.35 : 0.4, release: release))
                }
            }
        }
        return (PianoSynth.render(notes: notes, duration: session.duration + 0.5, seed: seed), session)
    }

    /// The tap-along latency check on the synthetic piano: what delay does
    /// the ear itself add between a strike and its reported onset?
    static func measuredLatency() -> Double? {
        let tap = Lesson(id: "tap", title: "Tap", summary: "", order: 0, tempo: 80, timeSignature: [4, 4],
                         keySignature: 0, hands: .right,
                         events: (0..<8).map { LessonEvent(beat: Double($0), duration: 1, notes: [60], hand: .right) })
        let (audio, session) = perform(tap, jitter: 0)
        let run = listen(audio, session: session, latency: 0)
        return LatencyEstimator.estimate(onsets: run.onsets, beats: session.steps.indices.map { session.time(ofStep: $0) })
    }

    @Test func tapAlongFindsTheEarsDelay() throws {
        let latency = try #require(Self.measuredLatency())
        // The analysis window reports an onset a little after the strike.
        #expect(latency >= -0.03 && latency < 0.1, "latency \(latency)")
    }

    @Test(arguments: ["03-five-finger-walk", "04-hot-cross-buns", "06-ode-to-joy", "13-twinkle-together"])
    func steadyPlayingEarnsThreeStars(_ id: String) throws {
        let latency = try #require(Self.measuredLatency())
        let lesson = LessonPlaythroughTests.lesson(id)
        let (audio, session) = Self.perform(lesson)
        let run = Self.listen(audio, session: session, latency: latency)
        let s = run.session, onTime = s.count(.onTime), missed = s.count(.missed), stars = s.stars
        #expect(s.isFinished)
        #expect(missed == 0, "\(id)\n\(run.log.joined(separator: "\n"))")
        #expect(s.wrongNotes == 0, "\(id)\n\(run.log.joined(separator: "\n"))")
        #expect(Double(onTime) >= 0.9 * Double(s.steps.count), "\(id): \(onTime) of \(s.steps.count) on time\n\(run.log.joined(separator: "\n"))")
        #expect(stars == 3)
    }

    @Test func lateAndSkippedNotesAreJudged() throws {
        let latency = try #require(Self.measuredLatency())
        let lesson = LessonPlaythroughTests.lesson("03-five-finger-walk")
        // Dragging 170 ms behind the beat: late, not missed. (The ear's delay
        // varies by a few tens of ms from note to note, so allow a couple of
        // borderline "on time" calls.)
        let late = Self.listen(Self.perform(lesson, offset: 0.17, jitter: 0.01).audio,
                               session: PlayModeSession(lesson: lesson), latency: latency)
        let lateCount = late.session.count(.late), lateSteps = late.session.steps.count
        #expect(lateCount >= lateSteps - 2, "\(late.log.joined(separator: "\n"))")
        #expect(late.session.count(.missed) == 0)
        #expect(late.session.stars < 3)
        #expect(late.session.overallDrift == .dragging)

        // Leaving out three notes: exactly those are missed, the rest count.
        let skip: Set<Int> = [2, 5, 6]
        let gappy = Self.listen(Self.perform(lesson, skip: skip).audio,
                                session: PlayModeSession(lesson: lesson), latency: latency)
        let missed = Set(gappy.session.judgements.indices.filter { gappy.session.judgements[$0] == .missed })
        #expect(missed == skip, "\(gappy.log.joined(separator: "\n"))")
        #expect(gappy.session.wrongNotes == 0)
    }

    /// The real recording that prompted the wider windows: a kid playing
    /// "C, D, E" right but rushing, ending half a second ahead. Every note
    /// must count, and Pip must notice the rushing.
    @Test func rushingKidStillGetsCredit() throws {
        var s = PlayModeSession(lesson: LessonPlaythroughTests.lesson("02-c-d-e"))
        let ahead = [0, -0.095, -0.095, -0.07, -0.16, -0.31, -0.245, -0.34, -0.46, -0.53, -0.275]
        #expect(s.steps.count == ahead.count)
        for (i, dt) in ahead.enumerated() {
            let notes = s.expected
            let event = s.handle(Self.verdict(notes), onset: s.time(ofStep: i) + dt)
            guard case .judged(step: i, let j) = event else { Issue.record("step \(i): \(event)"); return }
            #expect(j != .missed, "step \(i)")
            if i == 6 { #expect(s.drift == .rushing) }
        }
        #expect(s.count(.missed) == 0)
        #expect(s.count(.onTime) >= 4)
        #expect(s.overallDrift == .rushing)
    }

    @Test func rushingThroughASongIsEarlyNotMissed() throws {
        let latency = try #require(Self.measuredLatency())
        let lesson = LessonPlaythroughTests.lesson("04-hot-cross-buns")
        let run = Self.listen(Self.perform(lesson, offset: -0.18, jitter: 0.03).audio,
                              session: PlayModeSession(lesson: lesson), latency: latency)
        #expect(run.session.isFinished)
        #expect(run.session.count(.missed) == 0, "\(run.log.joined(separator: "\n"))")
        #expect(run.session.overallDrift == .rushing)
    }

    @Test func halfSpeedWorksToo() throws {
        let latency = try #require(Self.measuredLatency())
        let lesson = LessonPlaythroughTests.lesson("04-hot-cross-buns")
        let (audio, session) = Self.perform(lesson, tempoScale: 0.5)
        let run = Self.listen(audio, session: session, latency: latency)
        let stars = run.session.stars
        #expect(stars == 3, "\(run.log.joined(separator: "\n"))")
    }
}

