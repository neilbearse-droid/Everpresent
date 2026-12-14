import Foundation
import Testing
@testable import PianoEar
@testable import PianoLessons

/// Ear Detective: playing tunes by ear.
struct EarDetectiveTests {
    @Test func everyRankHasPlentyOfCases() {
        for rank in EarDetective.Rank.allCases {
            let cases = EarDetective.cases(rank)
            #expect(cases.count >= (rank == .rookie ? 6 : 20), "\(rank): \(cases.count)")
            for c in cases {
                #expect(c.notes.count == rank.length)
                #expect(c.notes.allSatisfy { (53...79).contains($0) }, "\(c.id): \(c.notes)")
                #expect(Set(c.notes).count >= 2)
                #expect(c.lesson.problems().filter { !$0.contains("whole bars") && !$0.contains("cannot be drawn") && !$0.contains("crosses") }.isEmpty,
                        "\(c.id): \(c.lesson.problems())")
                #expect(!Teacher.demo(of: c.lesson).isEmpty)
            }
        }
        // Ode to Joy starts E E F.
        let ode = EarDetective.cases(.detective).first { $0.lessonID == "06-ode-to-joy" }.map { Array($0.notes.prefix(3)) }
        #expect(ode == [64, 64, 65])
        #expect(EarDetective.cases(.inspector).contains { $0.transpose != 0 })
    }

    @Test func nextCasePrefersUnsolvedAndIsStableForTheDay() {
        let all = EarDetective.cases(.detective)
        let a = EarDetective.next(.detective, solved: [], seed: "20270104")
        #expect(a == EarDetective.next(.detective, solved: [], seed: "20270104"))
        let solvedAllButOne = Set(all.dropLast().map(\.id))
        #expect(EarDetective.next(.detective, solved: solvedAllButOne, seed: "x")?.id == all.last?.id)
    }

    @Test func cluesPointTheRightWay() {
        #expect(EarDetective.clue(heard: 60, target: 62).contains("higher"))
        #expect(EarDetective.clue(heard: 67, target: 60).contains("lower"))
        #expect(EarDetective.clue(heard: 61, target: 62).contains("close"))
        #expect(EarDetective.clue(heard: 48, target: 60).contains("octave"))
        #expect(EarDetective.stars(wrong: 1, hints: 0, length: 3) == 3)
        #expect(EarDetective.stars(wrong: 5, hints: 0, length: 3) == 2)
        #expect(EarDetective.stars(wrong: 9, hints: 2, length: 3) == 1)
    }

    @Test func solvingCountsForBadges() {
        let c = EarDetective.cases(.rookie)[0]
        let facts = AchievementFacts(records: [PlayRecord(lessonID: c.id, date: Date(), stars: 2, mode: "detective")], streak: 0)
        #expect(Achievements.all.first { $0.id == "detective-1" }!.test(facts))
    }

    /// A synthetic kid finds each note of a case on the synthetic piano.
    @Test func theEarHearsEachNoteOfACase() {
        for rank in EarDetective.Rank.allCases {
            for c in EarDetective.cases(rank).prefix(5) {
                var single = c.lesson
                single.events = c.notes.enumerated().map { LessonEvent(beat: Double($0.offset), duration: 1, notes: [$0.element], hand: .right) }
                let r = LessonPlaythroughTests.play(single)
                #expect(r.session.isFinished && r.session.wrongAttempts == 0, "\(c.id)")
            }
        }
    }
}
