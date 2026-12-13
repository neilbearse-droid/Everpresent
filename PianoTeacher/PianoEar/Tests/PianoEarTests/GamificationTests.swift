import Foundation
import Testing
@testable import PianoLessons

struct GamificationTests {
    let day = Date(timeIntervalSince1970: 1_765_800_000) // a fixed afternoon

    @Test func levelsClimbAndGetHarder() {
        #expect(PlayerLevel(xp: 0).level == 1)
        #expect(PlayerLevel(xp: 59).level == 1)
        #expect(PlayerLevel(xp: 60).level == 2)
        #expect(PlayerLevel(xp: 60).into == 0)
        #expect(PlayerLevel.cost(of: 5) > PlayerLevel.cost(of: 1))
        #expect(PlayerLevel.levelsGained(from: 50, to: 160) == [2, 3])
        #expect(PlayerLevel.levelsGained(from: 70, to: 80).isEmpty)
        // A lesson is ~60-90 XP: the first levels come in the first lessons.
        #expect(PlayerLevel(xp: 90).level == 2)
        #expect(PlayerLevel(xp: 5000).title == "Maestro" || PlayerLevel(xp: 5000).level < 28)
    }

    @Test func questsAreStableVariedAndCompletable() {
        let q = DailyQuests.quests(on: day)
        #expect(q.count == 3)
        #expect(Set(q.map(\.kind)).count == 3)
        #expect(DailyQuests.quests(on: day) == q)
        // Different days give different sets at least sometimes.
        let week = (0..<7).map { DailyQuests.quests(on: day.addingTimeInterval(Double($0) * 86400)).map(\.id) }
        #expect(Set(week.map { $0.joined() }).count > 2)

        let lesson = PlayRecord(lessonID: "01-middle-c", date: day, stars: 3, accuracy: 1, xp: 85,
                                mode: "teach", bestCombo: 6, earFirstTry: 2, greatRhythms: 1,
                                duets: 1, spotDrills: 1, seconds: 700)
        let rush = PlayRecord(lessonID: ArcadeGame.noteRush.rawValue, date: day, xp: 20, mode: "arcade",
                              seconds: 60, score: 400)
        let pipSays = PlayRecord(lessonID: ArcadeGame.pipSays.rawValue, date: day, xp: 20, mode: "arcade",
                                 seconds: 60, score: 8)
        let chart = PlayRecord(lessonID: "songbook:starter-pop-loop", date: day, xp: 15, mode: "songbook", seconds: 90)
        // Every quest in the pool can be finished in one good day.
        for quest in DailyQuests.pool {
            let today = quest.kind == .lessons ? [lesson, lesson, rush, pipSays, chart] : [lesson, rush, pipSays, chart]
            if quest.kind == .threeStars && quest.target > 1 { continue }
            #expect(quest.isDone(today: today, everBefore: []), "\(quest.title)")
        }
        let chest = PlayRecord(lessonID: "chest-unit-1", date: day, xp: 500, mode: "chest")
        #expect(!Quest(kind: .xp, target: 40, reward: 1).isDone(today: [chest], everBefore: []))
        #expect(!Quest(kind: .newLesson, target: 1, reward: 1).isDone(today: [lesson], everBefore: [lesson]))
        #expect(Quest(kind: .xp, target: 40, reward: 1).claimID(on: day).hasPrefix("quest-2025"))
    }

    @Test func achievementsUnlockFromHistory() {
        let empty = AchievementFacts(records: [], streak: 0)
        #expect(Achievements.earned(empty).isEmpty)
        let first = PlayRecord(lessonID: "01-middle-c", date: day, stars: 2, xp: 60, mode: "teach", bestCombo: 5)
        let better = PlayRecord(lessonID: "01-middle-c", date: day.addingTimeInterval(60), stars: 3, xp: 70, mode: "teach")
        let after = AchievementFacts(records: [first, better], streak: 3)
        let ids = Set(Achievements.earned(after).map(\.id))
        #expect(ids.isSuperset(of: ["first-lesson", "perfect", "combo-5", "streak-3", "comeback"]))
        #expect(!ids.contains("combo-8"))
        let new = Achievements.newlyEarned(before: AchievementFacts(records: [first], streak: 3), after: after)
        #expect(Set(new.map(\.id)) == ["perfect", "comeback"])
        #expect(Set(Achievements.all.map(\.id)).count == Achievements.all.count)

        let unit = Course.units[0].lessonIDs.map { PlayRecord(lessonID: $0, date: day, stars: 3, mode: "teach") }
        let unitIDs = Set(Achievements.earned(AchievementFacts(records: unit, streak: 0)).map(\.id))
        #expect(unitIDs.isSuperset(of: ["unit-1", "unit-gold"]))
    }

    @Test func familyCupRanksThisWeekOnly() {
        let a = UUID(), b = UUID()
        let start = FamilyCup.weekStart(of: day)
        #expect(Calendar.current.component(.weekday, from: start) == 2)
        let old = PlayRecord(lessonID: "x", date: start.addingTimeInterval(-3600), xp: 999)
        let s = FamilyCup.standings([
            a: [PlayRecord(lessonID: "x", date: day, xp: 50), old],
            b: [PlayRecord(lessonID: "x", date: day, xp: 80)],
        ], now: day)
        #expect(s.map(\.playerID) == [b, a])
        #expect(s.map(\.xp) == [80, 50])
        let tie = FamilyCup.standings([a: [PlayRecord(lessonID: "x", date: day, xp: 10)],
                                       b: [PlayRecord(lessonID: "x", date: day, xp: 10)]], now: day)
        #expect(tie.map(\.rank) == [1, 1])
    }
}

struct BossTests {
    @Test func everyUnitEndsInABossThatPaysMore() {
        for u in Course.units {
            #expect(Course.isBoss(u.lessonIDs.last!))
            #expect(!Course.isBoss(u.lessonIDs.first!))
        }
        let boss = LessonLibrary.all.first { Course.isBoss($0.id) }!
        var run = TeacherRun(lesson: boss)
        while !run.isFinished { run.complete() }
        let plain = XP.total(perChallenge: Array(repeating: XP.forChallenge(mistakes: 0, usedHelp: false), count: run.challenges.count),
                             mistakes: 0, usedHelp: false)
        #expect(run.totalXP >= plain + XP.bossBonus) // plus combo bonuses
    }
}

struct MusicHistoryTests {
    @Test func everyStoryIsSoundAndReachable() {
        let lessonIDs = Set(LessonLibrary.all.map(\.id))
        #expect(Set(MusicHistory.all.map(\.id)).count == MusicHistory.all.count)
        for s in MusicHistory.all {
            #expect(!s.lessonIDs.isEmpty && s.lessonIDs.allSatisfy(lessonIDs.contains), "\(s.id) points at a missing lesson")
            #expect(s.facts.count >= 3, "\(s.id) needs three facts")
            #expect(s.options.indices.contains(s.answer) && Set(s.options).count == s.options.count)
            #expect(s.facts.allSatisfy { $0.count <= 140 }, "\(s.id): keep facts short")
        }
        // A song belongs to at most one card.
        let all = MusicHistory.all.flatMap(\.lessonIDs)
        #expect(Set(all).count == all.count)
        // Every era has at least one card, and the timeline is in order.
        #expect(Set(MusicHistory.all.map(\.era)) == Set(Era.allCases))
        #expect(MusicHistory.timeline.map(\.year) == MusicHistory.timeline.map(\.year).sorted())
    }

    @Test func songsTellTheStoryThenAskAboutIt() {
        let run = Teacher.challenges(for: LessonLibrary.all.first { $0.id == "song-fur-elise" }!)
        let story = run.firstIndex { $0.kind == .story }!
        let quiz = run.lastIndex { $0.kind == .quiz && $0.storyID == "beethoven" }!
        #expect(story <= 2 && story < quiz && quiz == run.count - 2)
        #expect(MusicHistory.collected(finishedLessons: ["06-ode-to-joy"]).map(\.id) == ["beethoven"])
    }

    @Test func historyBadges() {
        let day = Date()
        let recs = ["29-minuet-in-g", "06-ode-to-joy", "song-mountain-king", "song-saints", "19-frere-jacques"]
            .map { PlayRecord(lessonID: $0, date: day, stars: 1, mode: "teach") }
        let ids = Set(Achievements.earned(AchievementFacts(records: recs, streak: 0)).map(\.id))
        #expect(ids.isSuperset(of: ["historian", "time-traveller"]))
    }
}
