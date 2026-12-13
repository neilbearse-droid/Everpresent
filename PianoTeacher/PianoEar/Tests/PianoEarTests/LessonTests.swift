import Foundation
import Testing
import PianoEar
@testable import PianoLessons

/// Phase 2: lesson files, wait-mode flow and notation layout.
struct LessonTests {
    @Test func bundledLessonsLoadAndAreValid() {
        let lessons = LessonLibrary.bundled()
        #expect(lessons.count >= 5)
        #expect(Set(lessons.map(\.id)).count == lessons.count, "lesson ids must be unique")
        #expect(lessons.map(\.order) == lessons.map(\.order).sorted())
        for lesson in lessons {
            #expect(lesson.problems().isEmpty, "\(lesson.id): \(lesson.problems())")
            // Every lesson must also lay out without crashing and draw every note.
            let layout = ScoreLayout(lesson: lesson)
            let noteCount = lesson.events.reduce(0) { $0 + $1.notes.count }
            #expect(layout.heads.count == noteCount, "\(lesson.id)")
            #expect(layout.barlines.count == lesson.barCount - 1, "\(lesson.id)")
        }
    }

    @Test func validationCatchesMistakes() {
        var lesson = Self.tiny()
        lesson.events[0].duration = 1.25          // not drawable
        lesson.events[1].notes = [20]             // out of range
        lesson.events[2].fingers = [1, 2]         // wrong count
        let p = lesson.problems()
        #expect(p.contains { $0.contains("cannot be drawn") })
        #expect(p.contains { $0.contains("outside") })
        #expect(p.contains { $0.contains("fingers for") })
        #expect(p.contains { $0.contains("whole bars") })
    }

    @Test func waitModeFlowAndStars() {
        var s = WaitModeSession(lesson: Self.tiny(), now: Date(timeIntervalSince1970: 0))
        #expect(s.steps.count == 3)          // the rest is skipped
        #expect(s.expected == [60])
        // Stale verdict for some other note set: ignored.
        #expect(s.handle(Self.verdict([62], ok: true)) == .ignored)
        // Wrong note: stay, count it.
        #expect(s.handle(Self.verdict([60], ok: false, wrong: [61])) == .tryAgain(heard: [61]))
        // Partial / nothing wrong: not held against the kid.
        #expect(s.handle(Self.verdict([60], ok: false)) == .ignored)
        #expect(s.handle(Self.verdict([60], ok: true)) == .advanced(from: 0))
        #expect(s.expected == [62])
        #expect(s.handle(Self.verdict([62], ok: true)) == .advanced(from: 1))
        #expect(s.stars == 0)
        #expect(s.handle(Self.verdict([64], ok: true)) == .finished)
        #expect(s.isFinished && s.expected.isEmpty)
        #expect(s.wrongAttempts == 1)
        #expect(abs(s.accuracy - 2.0 / 3.0) < 1e-9)
        #expect(s.stars == 1)
        s.restart()
        #expect(s.current == 0 && !s.isFinished && s.wrongAttempts == 0)
    }

    @Test func chordsGroupIntoOneStep() {
        let lesson = Lesson(id: "x", title: "x", summary: "", order: 0, tempo: 80, timeSignature: [4, 4],
                            keySignature: 0, hands: .both, events: [
            LessonEvent(beat: 0, duration: 4, notes: [60, 64], hand: .right),
            LessonEvent(beat: 0, duration: 4, notes: [48], hand: .left),
        ])
        let steps = WaitModeSession.steps(for: lesson)
        #expect(steps.count == 1 && steps[0].notes == [48, 60, 64])
        let layout = ScoreLayout(lesson: lesson)
        #expect(layout.heads.filter { $0.staff == .bass }.map(\.midi) == [48])
        #expect(layout.heads.filter { $0.staff == .treble }.count == 2)
    }

    @Test func layoutSpellingLedgersAndStems() {
        // Middle C in the treble staff sits on one ledger line below.
        #expect(ScoreLayout.ledgers(step: 28, staff: .treble) == [28])
        #expect(ScoreLayout.ledgers(step: 30, staff: .treble).isEmpty)
        // Spelling: C#4 vs Db4.
        #expect(ScoreLayout.spell(61, preferFlats: false).alter == 1)
        #expect(ScoreLayout.spell(61, preferFlats: true).alter == -1)
        // G major has F#.
        #expect(ScoreLayout.keyAlterations(1)[3] == 1)
        #expect(ScoreLayout.baseDuration(1.5) == (1, true))
        #expect(ScoreLayout.baseDuration(2) == (2, false))

        let lesson = Lesson(id: "x", title: "x", summary: "", order: 0, tempo: 80, timeSignature: [4, 4],
                            keySignature: 0, hands: .right, events: [
            LessonEvent(beat: 0, duration: 1, notes: [61], hand: .right),   // C#4: sharp
            LessonEvent(beat: 1, duration: 1, notes: [61], hand: .right),   // carried in bar: none
            LessonEvent(beat: 2, duration: 1, notes: [60], hand: .right),   // C natural
            LessonEvent(beat: 3, duration: 0.5, notes: [72], hand: .right), // eighth, stem down
            LessonEvent(beat: 3.5, duration: 0.5, notes: [], hand: .right), // eighth rest
        ])
        let l = ScoreLayout(lesson: lesson)
        #expect(l.heads.map(\.accidental) == [.sharp, nil, .natural, nil])
        #expect(l.stems.count == 4)
        #expect(l.stems[0].up && !l.stems[3].up)
        #expect(l.stems[3].flags == 1)
        #expect(l.rests.count == 1 && l.rests[0].kind == .eighth)
        // Events move left to right.
        let xs = (0..<5).compactMap { l.eventX[$0] }
        #expect(xs.count == 5 && xs == xs.sorted() && Set(xs).count == 5)
        #expect(l.width > l.finalBarline)
    }

    // MARK: - Helpers

    /// C, D, rest, E in one 4/4 bar... with one beat missing on purpose
    /// (validation test expects "whole bars").
    /// Phase 3: chords. A second puts one head on the other side of the
    /// stem, nearby accidentals take separate columns, and stacked finger
    /// numbers read top to bottom like the notes.
    @Test func chordLayout() {
        let lesson = Lesson(id: "chords", title: "Chords", summary: "", order: 0, tempo: 80, timeSignature: [4, 4],
                            keySignature: 0, hands: .both, events: [
            // C4 D4: a second. Fingers given in pitch order.
            LessonEvent(beat: 0, duration: 1, notes: [60, 62], hand: .right, fingers: [1, 2]),
            // F#4 A#4: two sharps a third apart need two columns.
            LessonEvent(beat: 1, duration: 1, notes: [66, 70], hand: .right, fingers: [2, 4]),
            LessonEvent(beat: 2, duration: 2, notes: [64, 67, 72], hand: .right, fingers: [1, 3, 5]),
            LessonEvent(beat: 0, duration: 4, notes: [48, 52, 55], hand: .left, fingers: [5, 3, 1]),
        ])
        #expect(lesson.problems().isEmpty, "\(lesson.problems())")
        let layout = ScoreLayout(lesson: lesson)

        let second = layout.heads.filter { $0.eventIndex == 0 }
        #expect(Set(second.map { $0.xOffset != 0 }) == [true, false], "one head of a second moves across the stem")
        let sharps = layout.heads.filter { $0.eventIndex == 1 }
        #expect(Set(sharps.map(\.accidentalColumn)) == [0, 1])
        let triad = layout.heads.filter { $0.eventIndex == 2 }
        #expect(triad.allSatisfy { $0.xOffset == 0 })

        // Highest note's finger on top, above the staff and below it.
        func column(_ i: Int) -> [Int] {
            layout.fingers.filter { $0.eventIndex == i }.sorted { $0.step > $1.step }.map(\.number)
        }
        #expect(column(2) == [5, 3, 1])
        #expect(column(3) == [1, 3, 5])
        // The score grows to fit the stack under the bass staff.
        #expect(layout.spaceBelow > 5)
        #expect(layout.height > 22)
    }

    static func tiny() -> Lesson {
        Lesson(id: "tiny", title: "Tiny", summary: "", order: 0, tempo: 80, timeSignature: [4, 4],
               keySignature: 0, hands: .right, events: [
            LessonEvent(beat: 0, duration: 1, notes: [60], hand: .right, fingers: [1]),
            LessonEvent(beat: 1, duration: 1, notes: [62], hand: .right, fingers: [2]),
            LessonEvent(beat: 2, duration: 0.5, notes: [], hand: .right),
            LessonEvent(beat: 2.5, duration: 1, notes: [64], hand: .right, fingers: [3]),
        ])
    }

    static func verdict(_ expected: Set<Int>, ok: Bool, wrong: Set<Int> = []) -> Verdict {
        Verdict(expected: expected, matched: ok ? expected : [], missing: ok ? [] : expected,
                wrong: wrong, onsetTime: 0, decidedAt: 0)
    }
}
