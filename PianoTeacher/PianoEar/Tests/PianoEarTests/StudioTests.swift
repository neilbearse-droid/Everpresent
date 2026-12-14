import Foundation
import Testing
@testable import PianoEar
@testable import PianoLessons

/// The Studio: the buddy as a real teacher (homework, daily practice,
/// technique, sight reading, ear tests, review and mock exams).
struct StudioTests {
    static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto")!
        return c
    }()
    static func day(_ n: Int, hour: Int = 17) -> Date {
        let start = cal.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: hour))!   // a Monday
        return cal.date(byAdding: .day, value: n, to: start)!
    }

    // MARK: Material

    @Test func everyLevelHasRepertoireTechniqueAndRealisticTimes() {
        for level in ExamLevel.allCases {
            #expect(level.repertoire.count >= level.piecesNeeded, "\(level)")
            #expect(level.piecesNeeded >= 4, "\(level)")
            #expect(Technique.drills(for: level).count >= 5, "\(level)")
            #expect(level.typicalMonths.lowerBound >= 4)
        }
        // A beginner's road to Level 3 is years, not weeks.
        let months = ExamLevel.allCases.map(\.typicalMonths.lowerBound).reduce(0, +)
        #expect(months >= 30)
    }

    @Test func techniqueAndSightReadingAreValidMusic() {
        for level in ExamLevel.allCases {
            for d in Technique.drills(for: level) {
                #expect(d.problems().isEmpty, "\(d.id): \(d.problems())")
                #expect(LessonLibrary.lesson(d.id) == d)
                #expect(d.events.filter { !$0.isRest }.allSatisfy { $0.fingers?.count == $0.notes.count }, "\(d.id)")
            }
            for n in 0..<40 {
                let id = SightReading.id(level, day: "2027010\(n % 10)-\(n)")
                let l = try! #require(SightReading.lesson(id: id))
                #expect(l.problems().isEmpty, "\(id): \(l.problems())")
                #expect(l == SightReading.lesson(id: id), "same id, same piece")
                // Ends on the home note.
                let last = l.events.last { !$0.isRest }!.notes[0]
                let tonic = [0, 7, 5, 2].contains((last % 12)) ? true : false
                #expect(tonic, "\(id) ends on \(last)")
            }
        }
        // Different days, different pieces.
        #expect(SightReading.lesson(id: "sight-level1-20270101") != SightReading.lesson(id: "sight-level1-20270102"))
    }

    @Test func scaleFingeringsAreTheStandardOnes() {
        let c = try! #require(Technique.lesson(id: "tech-level1-scale-C-rh"))
        #expect(c.events.prefix(8).map { $0.fingers![0] } == [1, 2, 3, 1, 2, 3, 4, 5])
        #expect(c.events.prefix(8).map { $0.notes[0] } == [60, 62, 64, 65, 67, 69, 71, 72])
        let lh = try! #require(Technique.lesson(id: "tech-level1-scale-C-lh"))
        #expect(lh.events.prefix(8).map { $0.fingers![0] } == [5, 4, 3, 2, 1, 3, 2, 1])
        let two = try! #require(Technique.lesson(id: "tech-level3-scale2-C-lh"))
        #expect(two.events.prefix(15).map { $0.fingers![0] } == [5, 4, 3, 2, 1, 3, 2, 1, 4, 3, 2, 1, 3, 2, 1])
        let f = try! #require(Technique.lesson(id: "tech-level1-scale-F-rh"))
        #expect(f.events.prefix(8).map { $0.fingers![0] } == [1, 2, 3, 4, 1, 2, 3, 4])
        #expect(f.events[3].notes == [70])        // B flat
    }

    @Test func drillsHaveEarTestsAndTheory() {
        for level in ExamLevel.allCases {
            let d = try! #require(StudioDrill.make(id: StudioDrill.id(level, day: "20270104")))
            let kinds = d.challenges.map(\.kind)
            #expect(kinds.prefix(3) == [.rhythmEcho, .copyByEar, .whichNote], "\(level)")
            #expect(kinds.filter { $0 == .quiz }.count == 2, "\(level)")
            let exam = try! #require(StudioDrill.make(id: StudioDrill.id(level, day: "", exam: true)))
            #expect(!exam.challenges.contains { $0.kind == .quiz })
            #expect(LessonLibrary.lesson(d.lesson.id) != nil)
        }
    }

    // MARK: Played on the synthetic piano

    @Test(arguments: [
        "tech-prepA-five-C-rh", "tech-prepA-five-G-lh", "tech-prepA-triad-C-rh",
        "tech-level1-scale-F-rh", "tech-level1-scale-Am-lh", "tech-level2-arp-G-rh", "tech-level3-scale2-G-rh",
    ])
    func techniqueAtSpeedEarnsThreeStars(_ id: String) throws {
        let latency = try #require(PlayModeTests.measuredLatency())
        let lesson = try #require(LessonLibrary.lesson(id))
        let (audio, session) = PlayModeTests.perform(lesson)
        let run = PlayModeTests.listen(audio, session: session, latency: latency)
        let missed = run.session.count(.missed), stars = run.session.stars
        #expect(missed == 0, "\(id)\n\(run.log.joined(separator: "\n"))")
        #expect(stars == 3, "\(id)")
    }

    @Test(arguments: ExamLevel.allCases)
    func sightReadingCanBePlayed(_ level: ExamLevel) throws {
        for day in ["20270104", "20270105", "20270106"] {
            let lesson = try #require(SightReading.lesson(id: SightReading.id(level, day: day)))
            let r = LessonPlaythroughTests.play(lesson)
            #expect(r.session.isFinished && r.session.wrongAttempts == 0, "\(lesson.id)\n\(r.log.suffix(6).joined(separator: "\n"))")
        }
    }

    // MARK: A student's first weeks

    @Test func aBrandNewStudentGetsHomeworkAndAFullDailyPlan() {
        let hw = Studio.homework(records: [], week: 0, weekStart: Self.day(0, hour: 0), calendar: Self.cal)
        #expect(hw.level == .prepA)
        #expect(hw.items.filter { $0.kind == .newLesson }.count == 3)
        #expect(hw.items.filter { $0.kind == .technique }.count == 2)
        let plan = Studio.dailyPlan(records: [], homework: hw, favouriteSong: nil, now: Self.day(0), calendar: Self.cal)
        let kinds = plan.map(\.kind)
        #expect(kinds == [.technique, .newLesson, .sightReading, .earAndTheory, .fun])
        #expect(plan.allSatisfy { !$0.done })
        let minutes = plan.map(\.minutes).reduce(0, +)
        #expect((10...25).contains(minutes))
        let note = Studio.teacherNote(buddy: .roo, name: "Neil", records: [], homework: hw, plan: plan, now: Self.day(0), calendar: Self.cal)
        #expect(note.contains("Roo") && note.contains("Neil"))
    }

    @Test func doingThePlanTicksItOff() {
        let hw = Studio.homework(records: [], week: 0, weekStart: Self.day(0, hour: 0), calendar: Self.cal)
        let plan = Studio.dailyPlan(records: [], homework: hw, favouriteSong: "Our song", now: Self.day(0), calendar: Self.cal)
        var records: [PlayRecord] = []
        for item in plan {
            switch item.action {
            case .teach(let id): records.append(PlayRecord(lessonID: id, date: Self.day(0), stars: 3, accuracy: 1, mode: "teach"))
            case .learn(let id): records.append(PlayRecord(lessonID: id, date: Self.day(0), stars: 3, accuracy: 0.9))
            case .play(let id, let t): records.append(PlayRecord(lessonID: id, date: Self.day(0), stars: 2, accuracy: 0.8, mode: "play", tempoPercent: t))
            case .drill(let id): records.append(PlayRecord(lessonID: id, date: Self.day(0), stars: 3, accuracy: 1, mode: "teach"))
            case .songBook: records.append(PlayRecord(lessonID: "songbook:x", date: Self.day(0), stars: 3, mode: "songbook"))
            case .arcade: records.append(PlayRecord(lessonID: "arcade-rush", date: Self.day(0), mode: "arcade"))
            case .perform, .breathe, .fixIt: break
            }
        }
        let after = Studio.dailyPlan(records: records, homework: hw, favouriteSong: "Our song", now: Self.day(0, hour: 19), calendar: Self.cal)
        #expect(after.allSatisfy { $0.done }, "\(after.filter { !$0.done }.map(\.title))")
        // Tomorrow is a new day: a new sight-reading piece, nothing ticked.
        let tomorrow = Studio.dailyPlan(records: records, homework: hw, favouriteSong: "Our song", now: Self.day(1), calendar: Self.cal)
        #expect(!tomorrow.contains { $0.kind == .sightReading && $0.done })
        #expect(tomorrow.first { $0.kind == .sightReading }?.action != after.first { $0.kind == .sightReading }?.action)
        let note = Studio.teacherNote(buddy: .pip, name: nil, records: records, homework: hw, plan: after, now: Self.day(0, hour: 19), calendar: Self.cal)
        #expect(note.hasPrefix("All done for today"))
    }

    @Test func homeworkStaysPutDuringTheWeekAndPolishesBeforeMovingOn() {
        let first = Studio.homework(records: [], week: 0, weekStart: Self.day(0, hour: 0), calendar: Self.cal)
        // Mid-week, the kid learns all three new lessons: homework does not change.
        let learned = first.items.filter { $0.kind == .newLesson }.map {
            PlayRecord(lessonID: $0.lessonID, date: Self.day(2), stars: 3, accuracy: 1, mode: "teach")
        }
        let midweek = Studio.homework(records: learned, week: 0, weekStart: Self.day(0, hour: 0), calendar: Self.cal)
        #expect(midweek == first)

        // Learn every song up to the third, without polishing any: next
        // week's homework asks for polishing and holds back on new pieces.
        let ids = ExamLevel.prepA.lessonIDs
        let songs = ExamLevel.prepA.repertoire
        let upTo = ids.firstIndex(of: songs[2])!
        let records = ids[...upTo].map { PlayRecord(lessonID: $0, date: Self.day(3), stars: 3, accuracy: 1, mode: "teach") }
        let week2 = Studio.homework(records: records, week: 1, weekStart: Self.day(7, hour: 0), calendar: Self.cal)
        let polish = week2.items.filter { $0.kind == .polish }
        #expect(polish.count == 2)
        #expect(polish.allSatisfy { $0.tempoPercent == 75 })
        #expect(week2.items.filter { $0.kind == .newLesson }.count == 1)

        // Steady at 75%: the goal moves to full speed. Polished at 100%: it's done.
        var more = records
        more.append(PlayRecord(lessonID: polish[0].lessonID, date: Self.day(8), stars: 2, accuracy: 0.8, mode: "play", tempoPercent: 75))
        let week3 = Studio.homework(records: more, week: 2, weekStart: Self.day(14, hour: 0), calendar: Self.cal)
        #expect(week3.items.first { $0.lessonID == polish[0].lessonID }?.tempoPercent == 100)
        more.append(PlayRecord(lessonID: polish[0].lessonID, date: Self.day(15), stars: 3, accuracy: 0.95, mode: "play", tempoPercent: 100))
        #expect(Studio.isDone(week3.items.first { $0.lessonID == polish[0].lessonID }!, records: more, calendar: Self.cal))
    }

    @Test func oldPiecesComeBackForReviewLessOftenOverTime() {
        let song = ExamLevel.prepA.repertoire[0]
        var records = [PlayRecord(lessonID: song, date: Self.day(0), stars: 3, accuracy: 1, mode: "play", tempoPercent: 100)]
        let prog = { Studio.progress(records, calendar: Self.cal) }
        // Polished once: due again a day later.
        #expect(Studio.reviewPick(prog: prog(), now: Self.day(0, hour: 20), calendar: Self.cal, excluding: []) == nil)
        #expect(Studio.reviewPick(prog: prog(), now: Self.day(1, hour: 18), calendar: Self.cal, excluding: []) == song)
        // Played well on three different days: now it waits four days.
        records.append(PlayRecord(lessonID: song, date: Self.day(1), stars: 3, accuracy: 1, mode: "play", tempoPercent: 100))
        records.append(PlayRecord(lessonID: song, date: Self.day(2), stars: 3, accuracy: 1, mode: "play", tempoPercent: 100))
        #expect(Studio.reviewPick(prog: prog(), now: Self.day(5), calendar: Self.cal, excluding: []) == nil)
        #expect(Studio.reviewPick(prog: prog(), now: Self.day(6, hour: 18), calendar: Self.cal, excluding: []) == song)
    }

    // MARK: Exams

    /// Everything for a level, done well.
    static func masteredLevel(_ level: ExamLevel, on date: Date) -> [PlayRecord] {
        var r: [PlayRecord] = level.lessonIDs.map { PlayRecord(lessonID: $0, date: date, stars: 3, accuracy: 1, mode: "teach") }
        r += level.repertoire.map { PlayRecord(lessonID: $0, date: date, stars: 3, accuracy: 0.95, mode: "play", tempoPercent: 100) }
        r += Technique.drills(for: level).map { PlayRecord(lessonID: $0.id, date: date, stars: 3, accuracy: 0.95, mode: "play", tempoPercent: 100) }
        for d in 0..<3 {
            r.append(PlayRecord(lessonID: StudioDrill.id(level, day: "d\(d)"), date: date, stars: 3, accuracy: 0.9, mode: "teach"))
            r.append(PlayRecord(lessonID: SightReading.id(level, day: "d\(d)"), date: date, stars: 3, accuracy: 0.9))
        }
        return r
    }

    @Test func readinessThenMockExamThenTheNextLevel() {
        #expect(Studio.readiness(.prepA, records: [], calendar: Self.cal).fraction == 0)
        var records = Self.masteredLevel(.prepA, on: Self.day(60))
        let ready = Studio.readiness(.prepA, records: records, calendar: Self.cal)
        #expect(ready.readyForExam, "\(ready)")

        // Take the mock exam: every task, first attempts.
        let start = Self.day(61, hour: 16)
        let tasks = MockExam.items(.prepA, records: records, calendar: Self.cal)
        #expect(tasks.count == 6)
        #expect(MockExam.mark(.prepA, records: records, since: start, calendar: Self.cal) == nil)
        for (i, t) in tasks.enumerated() {
            let at = start.addingTimeInterval(Double(i + 1) * 120)
            switch t.action {
            case .play(let id, let tempo): records.append(PlayRecord(lessonID: id, date: at, stars: 3, accuracy: 0.9, mode: "play", tempoPercent: tempo))
            case .learn(let id): records.append(PlayRecord(lessonID: id, date: at, stars: 2, accuracy: 0.8))
            case .drill(let id): records.append(PlayRecord(lessonID: id, date: at, stars: 2, accuracy: 0.7, mode: "teach"))
            default: Issue.record("unexpected exam task \(t)")
            }
        }
        // A second, better attempt at a piece doesn't count: first go only.
        if case .play(let id, _) = tasks[0].action {
            records.append(PlayRecord(lessonID: id, date: start.addingTimeInterval(2000), stars: 3, accuracy: 1, mode: "play", tempoPercent: 100))
        }
        let result = try! #require(MockExam.mark(.prepA, records: records, since: start, calendar: Self.cal))
        #expect(result.repertoire == 50 && result.technique == 22 && result.ear == 7 && result.sight == 8)
        #expect(result.total == 87 && result.grade == "First Class Honours" && result.passed)

        #expect(Studio.currentLevel(records) == .prepA)
        records.append(PlayRecord(lessonID: MockExam.id(.prepA), date: start.addingTimeInterval(3000), mode: "exam", score: result.total))
        #expect(Studio.currentLevel(records) == .prepB)
        let next = Studio.homework(records: records, week: 9, weekStart: Self.day(63, hour: 0), calendar: Self.cal)
        #expect(next.level == .prepB)
    }

    @Test func examGrades() {
        let r = { (t: Int) in MockExam.Result(repertoire: t, technique: 0, ear: 0, sight: 0).grade }
        #expect(r(95) == "First Class Honours with Distinction")
        #expect(r(72) == "Honours")
        #expect(r(61) == "Pass")
        #expect(r(40).hasPrefix("Not yet"))
    }
}
