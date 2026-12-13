import Foundation
import Testing
@testable import PianoEar
import PianoSynth
@testable import PianoLessons

/// The Arcade: game rules, fair scoring, and proof the ear can keep up with
/// a fast Note Rush sequence on the synthetic piano.
struct ArcadeTests {
    @Test func noteRushScoresStreaksAndNeverTakesPointsAway() {
        var rush = NoteRush(pool: [60, 62, 64, 65, 67], seed: 1)
        #expect(rush.multiplier == 1)
        for _ in 0..<4 { rush.hit() }
        #expect(rush.score == 40)
        #expect(rush.toNextMultiplier == 1)
        rush.hit()                                    // 5th in a row: ×2 from now on
        #expect(rush.multiplier == 2)
        let before = rush.score
        rush.miss()
        #expect(rush.score == before, "a wrong note never costs points")
        #expect(rush.streak == 0 && rush.multiplier == 1)
        #expect(rush.bestStreak == 5)
        for _ in 0..<20 { rush.hit() }
        #expect(rush.multiplier == 4, "×4 is the cap")
        #expect(rush.toNextMultiplier == nil)
        #expect(abs(rush.accuracy - 25.0 / 26.0) < 1e-9)
    }

    @Test func noteRushNeverRepeatsOrJumpsOntoAnOvertone() {
        let pool = [48, 50, 52, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69, 71, 72, 74, 76]
        var rush = NoteRush(pool: pool, seed: 9)
        var last = rush.target
        for _ in 0..<500 {
            rush.hit()
            let d = rush.target - last
            #expect(d != 0 && d != 12 && d != 19, "\(last) -> \(rush.target)")
            #expect(pool.contains(rush.target))
            last = rush.target
        }
    }

    @Test func pipSaysGrowsAndGivesOneSecondChance() {
        var game = PipSays(keys: [60, 62, 64, 65, 67], seed: 3)
        #expect(game.sequence.count == 2)
        #expect(game.score == 1)
        // Play round one back.
        #expect(game.play(game.sequence[0]) == .correct)
        #expect(game.play(game.sequence[1]) == .roundComplete)
        #expect(game.sequence.count == 3 && game.position == 0)
        // A wrong note: second chance, back to the start of the tune.
        let wrong = [60, 62, 64, 65, 67].first { $0 != game.sequence[0] }!
        #expect(game.play(wrong) == .secondChance)
        #expect(game.position == 0 && !game.isOver)
        #expect(game.play(game.sequence[0]) == .correct)
        // Another wrong note ends it.
        let wrong2 = [60, 62, 64, 65, 67].first { $0 != game.sequence[1] }!
        #expect(game.play(wrong2) == .gameOver)
        #expect(game.isOver && game.expected == nil)
        #expect(game.score == 2)
    }

    @Test func pipSaysNeverPlaysTheSameNoteThreeTimesRunning() {
        var game = PipSays(keys: [60, 62], seed: 11)
        for _ in 0..<40 {
            for n in game.sequence { _ = game.play(n) }
        }
        let s = game.sequence
        for i in 2..<s.count { #expect(!(s[i] == s[i - 1] && s[i] == s[i - 2])) }
    }

    @Test func medalsAndXP() {
        #expect(ArcadeGame.noteRush.medal(for: 99) == 0)
        #expect(ArcadeGame.noteRush.medal(for: 100) == 1)
        #expect(ArcadeGame.noteRush.medal(for: 650) == 3)
        #expect(ArcadeGame.noteRush.nextMedal(after: 150) == 300)
        #expect(ArcadeGame.pipSays.nextMedal(after: 10) == nil)
        #expect(ArcadeGame.noteRush.xp(for: 0) == 5)
        #expect(ArcadeGame.noteRush.xp(for: 5000) == 40)
        #expect(ArcadeGame.pipSays.xp(for: 6) == 23)
    }

    @Test func notePoolGrowsWithWhatHasBeenLearned() {
        let start = ArcadeNotes.pool(finishedLessons: [])
        #expect(start.notes == [60, 62, 64, 65, 67])
        #expect(!start.usesBass)
        let learnIDs = Dictionary(LessonLibrary.all.filter { $0.lessonKind == .learn }
            .compactMap { l in l.concept.map { ($0, l.id) } }, uniquingKeysWith: { a, _ in a })
        for c in ["treble-staff", "bass-clef", "sharps-flats"] { #expect(learnIDs[c] != nil, "no learn lesson for \(c)") }
        let all = ArcadeNotes.pool(finishedLessons: Set(["treble-staff", "bass-clef", "sharps-flats"].compactMap { learnIDs[$0] }))
        #expect(all.usesBass)
        #expect(all.notes.contains(48) && all.notes.contains(76) && all.notes.contains(61))
        #expect(all.notes == all.notes.sorted())
        #expect(ArcadeNotes.pipSaysKeys(finishedLessons: []).count == 5)
    }

    @Test func recordsAndRivals() {
        let a = UUID(), b = UUID()
        let now = Date()
        let mine = [PlayRecord(lessonID: ArcadeGame.noteRush.rawValue, date: now, mode: "arcade", score: 220)]
        let theirs = [PlayRecord(lessonID: ArcadeGame.noteRush.rawValue, date: now, mode: "arcade", score: 340),
                      PlayRecord(lessonID: ArcadeGame.pipSays.rawValue, date: now, mode: "arcade", score: 6)]
        #expect(ArcadeRecords.best(.noteRush, in: mine) == 220)
        #expect(ArcadeRecords.best(.pipSays, in: mine) == 0)
        let rival = ArcadeRecords.rival(.noteRush, others: [b: theirs])
        #expect(rival?.id == b && rival?.score == 340)
        #expect(ArcadeRecords.rival(.pipSays, others: [a: mine]) == nil)
    }

    @Test func arcadeCountsForQuestsAndBadgesButNotLessons() {
        let now = Date()
        let game = PlayRecord(lessonID: ArcadeGame.noteRush.rawValue, date: now, xp: 20, mode: "arcade",
                              seconds: 60, score: 640)
        #expect(!game.isLesson && game.isArcade && game.isPlaying)
        #expect(Quest(kind: .arcade, target: 1, reward: 10).isDone(today: [game], everBefore: []))
        #expect(Quest(kind: .rushScore, target: 200, reward: 15).isDone(today: [game], everBefore: []))
        #expect(!Quest(kind: .lessons, target: 1, reward: 10).isDone(today: [game], everBefore: []))
        #expect(Quest(kind: .xp, target: 20, reward: 10).isDone(today: [game], everBefore: []))
        let earned = Set(Achievements.earned(AchievementFacts(records: [game], streak: 1)).map(\.id))
        #expect(earned.contains("arcade-first") && earned.contains("rush-gold"))
        #expect(!earned.contains("first-lesson"))
    }

    @Test func recordBreakerCountsImprovements() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let scores = [100, 150, 140, 200, 260]
        let recs = scores.enumerated().map { i, s in
            PlayRecord(lessonID: ArcadeGame.noteRush.rawValue, date: t0.addingTimeInterval(Double(i) * 60),
                       mode: "arcade", score: s)
        }
        let earned = Set(Achievements.earned(AchievementFacts(records: recs, streak: 0)).map(\.id))
        #expect(earned.contains("record-breaker"))
        let fewer = Set(Achievements.earned(AchievementFacts(records: Array(recs.prefix(4)), streak: 0)).map(\.id))
        #expect(!fewer.contains("record-breaker"))
    }

    /// Pip Says through the ear: a kid plays back a 10-note tune (repeated
    /// notes included) from the bigger key window; every note is heard.
    @Test(arguments: [UInt64(4), 5, 6])
    func earFollowsPipSaysTunes(_ seed: UInt64) {
        var game = PipSays(keys: ArcadeNotes.pipSaysKeys(finishedLessons: Set(LessonLibrary.all.map(\.id))), seed: seed)
        while game.sequence.count < 10 {
            for n in game.sequence { _ = game.play(n) }
        }
        var lesson = TeacherTests.lesson("01-middle-c")
        lesson.events = game.sequence.enumerated().map { i, m in
            LessonEvent(beat: Double(i), duration: 1, notes: [m], hand: .right)
        }
        let r = LessonPlaythroughTests.play(lesson, gap: 0.6, seed: seed)
        #expect(r.session.isFinished, "\(game.sequence) stuck at \(r.session.current)\n\(r.log.suffix(4).joined(separator: "\n"))")
        #expect(r.session.wrongAttempts == 0, "false wrong\n\(r.log.joined(separator: "\n"))")
    }

    /// The ear keeps up with Note Rush: a synthetic kid plays 24 notes from
    /// the full pool at a brisk pace, every one is heard, none is "wrong".
    @Test(arguments: [UInt64(1), 2, 3])
    func earKeepsUpWithNoteRush(_ seed: UInt64) {
        let pool = ArcadeNotes.pool(finishedLessons: Set(LessonLibrary.all.map(\.id))).notes
        var rush = NoteRush(pool: pool, seed: seed)
        var events: [LessonEvent] = []
        for i in 0..<24 {
            events.append(LessonEvent(beat: Double(i), duration: 1, notes: [rush.target],
                                      hand: rush.target < 60 ? .left : .right))
            rush.hit()
        }
        var lesson = TeacherTests.lesson("01-middle-c")
        lesson.events = events
        let r = LessonPlaythroughTests.play(lesson, gap: 0.7, seed: seed)
        #expect(r.session.isFinished, "stuck at \(r.session.current)\n\(r.log.suffix(4).joined(separator: "\n"))")
        #expect(r.session.wrongAttempts == 0, "false wrong\n\(r.log.joined(separator: "\n"))")
    }
}
