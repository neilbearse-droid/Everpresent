import Foundation
import Testing
@testable import PianoLessons

@Suite("Skills check placement")
struct PlacementTests {

    @Test func everyRungPointsAtARealUnitInCourseOrder() {
        let titles = Course.units.map(\.title)
        var last = -1
        for cp in Placement.checkpoints {
            let i = titles.firstIndex(of: cp.unitTitle)
            #expect(i != nil, "\(cp.id): no unit \(cp.unitTitle)")
            if let i { #expect(i > last, "\(cp.id) is out of course order"); last = i }
            #expect(!WaitModeSession.steps(for: cp.lesson).isEmpty)
        }
    }

    @Test func beginnersStartAtTheVeryFirstLesson() {
        let r = Placement.beginner()
        #expect(r.startLessonID == Course.units[0].lessonIDs[0])
        #expect(r.skipped.isEmpty)
        #expect(r.level == .prepA)
        #expect(r.studioRecords().isEmpty)
    }

    @Test func passingRungsSkipTheirUnits() {
        // Passed keys, five-finger, treble, bass: start at Rhythm Grows.
        let r = Placement.result(passed: 4)
        #expect(Course.unit(containing: r.startLessonID)?.title == "Rhythm Grows")
        #expect(r.skipped.contains("01-middle-c"))
        #expect(!r.skipped.contains("04-hot-cross-buns"))
        #expect(r.level == .prepA)
    }

    @Test func aGapInTheLadderStartsAtTheFirstUnprovedUnit() {
        // Up to dotted rhythms proved; scales failed: start at Major and Minor,
        // not at Scales, because the units in between were never checked.
        let n = Placement.checkpoints.firstIndex { $0.id == "scale" }!
        let r = Placement.result(passed: n)
        #expect(Course.unit(containing: r.startLessonID)?.title == "Major and Minor")
        #expect(r.level == .level1)
    }

    @Test func passingEverythingStartsAfterTheLastCheckedUnit() {
        let r = Placement.result(passed: Placement.checkpoints.count)
        #expect(!r.startLessonID.isEmpty)
        #expect(r.level == .level3)
    }

    @Test func placementSteersTheStudioWithoutFakingStars() {
        // Chords proved, key signatures not: start Level 1 at Key Signatures.
        let r = Placement.result(passed: Placement.checkpoints.firstIndex { $0.id == "keysig" }!)
        #expect(Course.unit(containing: r.startLessonID)?.title == "Key Signatures")
        #expect(r.level == .level1)
        let records = r.studioRecords()
        #expect(Studio.currentLevel(records) == .level1)
        #expect(records.allSatisfy { $0.xp == 0 && !$0.isLesson })
        let prog = Studio.progress(records)
        #expect(prog["01-middle-c"]?.learned == true)
    }

    @Test func rhythmJudgeIgnoresTempoButHearsTheLengths() {
        let cp = Placement.checkpoints.first { $0.id == "dotted" }!
        let beats = WaitModeSession.steps(for: cp.lesson).map(\.beat)
        for spb in [0.4, 0.7, 1.1] {
            let times = beats.map { $0 * spb + Double.random(in: -0.04...0.04) }
            #expect(Placement.rhythmOK(beats, times: times, end: cp.lesson.lengthInBeats), "steady at \(spb)s a beat")
        }
        // Every note evenly spaced: the dotted rhythm is gone.
        let even = beats.indices.map { Double($0) * 0.6 }
        #expect(!Placement.rhythmOK(beats, times: even, end: cp.lesson.lengthInBeats))
    }

    @Test func slipsAndSlowReadingAreForgivenButGuessingIsNot() {
        let cp = Placement.checkpoints.first { $0.id == "treble" }!
        #expect(Placement.passes(cp, .init(finished: true, wrongAttempts: 1, seconds: 25)))
        #expect(!Placement.passes(cp, .init(finished: true, wrongAttempts: 6, seconds: 25)))
        #expect(!Placement.passes(cp, .init(finished: true, wrongAttempts: 0, seconds: 200)))
        #expect(!Placement.passes(cp, .init(finished: false, wrongAttempts: 0, seconds: 10)))
    }

    /// The ear can actually hear every rung on the synthetic piano, with no false "wrong".
    @Test(arguments: Placement.checkpoints.map(\.id))
    func theEarHearsEveryRung(_ id: String) {
        let cp = Placement.checkpoints.first { $0.id == id }!
        let r = LessonPlaythroughTests.play(cp.lesson)
        let finished = r.session.isFinished, wrong = r.session.wrongAttempts
        #expect(finished, "\(id) stuck at step \(r.session.current)\n\(r.log.suffix(6).joined(separator: "\n"))")
        #expect(wrong == 0, "\(id): false wrong flags")
    }
}
