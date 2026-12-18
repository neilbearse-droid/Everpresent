import Foundation
import Testing
@testable import PianoEar
@testable import PianoLessons

/// Piano Partners: duets for two players at one piano.
struct DuetTests {
    @Test func thereAreManyValidDuets() {
        let all = Duets.all
        #expect(all.count >= 25, "\(all.count) duets")
        #expect(all.filter(Duets.hasWrittenPart).count >= 10)
        for d in all {
            #expect(d.problems().isEmpty, "\(d.id): \(d.problems())")
            #expect(d.hands == .both)
            #expect(LessonLibrary.lesson(d.id) == d)
            // Both parts have notes, and the bottom part stays below the top.
            let top = d.events.filter { $0.hand == .right && !$0.isRest }
            let bottom = d.events.filter { $0.hand == .left && !$0.isRest }
            #expect(!top.isEmpty && !bottom.isEmpty, "\(d.id)")
            if Duets.hasWrittenPart(d) {
                #expect(bottom.flatMap(\.notes).max()! < top.flatMap(\.notes).min()!, "\(d.id)")
            }
        }
        // Minor-key tunes and 6/8 tunes don't get a made-up bottom part.
        #expect(Duets.lesson("duet:song-korobeiniki") == nil)
        #expect(Duets.lesson("duet:song-greensleeves") == nil)
    }

    @Test func writtenBottomPartFitsTheTune() {
        // Ode to Joy in C: bar 1 (E E F G) is C major, the last bar ends on C.
        let d = Duets.lesson("duet:06-ode-to-joy")!
        let bass = d.events.filter { $0.hand == .left && !$0.isRest }
        let tonicChord: Set<Int> = [0, 4, 7]
        #expect(bass.first.map { tonicChord.contains($0.notes[0] % 12) } == true)
        #expect(bass.last.map { tonicChord.contains($0.notes[0] % 12) } == true)
        // Every bass note sits in F2–B3, under the tune.
        #expect(bass.allSatisfy { (41...59).contains($0.notes[0]) })
    }

    @Test(arguments: Duets.all.map(\.id))
    func twoPlayersFinishTheDuet(_ id: String) {
        let d = Duets.lesson(id)!
        let r = LessonPlaythroughTests.play(d)
        #expect(r.session.isFinished, "\(id) stuck at \(r.session.current)\n\(r.log.suffix(6).joined(separator: "\n"))")
        #expect(r.session.wrongAttempts == 0, "\(id)")
        // Partners don't land together: the bottom part a bit early.
        let sloppy = LessonPlaythroughTests.play(d, leftHandEarly: 0.15)
        #expect(sloppy.session.isFinished, "\(id) (bottom part early) stuck at \(sloppy.session.current)\n\(sloppy.log.suffix(8).joined(separator: "\n"))")
    }

    @Test func duetsAreNotFixItBugsAndCountForBadges() {
        let d = Duets.all[0]
        #expect(FixIt.locate(d, beat: 0) == nil)
        let facts = AchievementFacts(records: [PlayRecord(lessonID: d.id, date: Date(), stars: 2, mode: "duet")], streak: 0)
        #expect(Achievements.all.first { $0.id == "partners-1" }!.test(facts))
    }
}
