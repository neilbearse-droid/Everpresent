import Foundation
import Testing
@testable import PianoLessons

@Suite struct BuddyMemoryTests {
    static let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    static let now = Date(timeIntervalSince1970: 1_800_000_000)   // a fixed "today"
    static func day(_ offset: Int, hour: Int = 17) -> Date {
        cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: now))!)!
    }
    static var song: Lesson { LessonLibrary.all.first { $0.lessonKind == .song }! }

    @Test func brandNewKidGetsAWelcome() {
        let goal = BuddyMemory.nextGoal(records: [], recital: nil, concert: nil, now: Self.now, calendar: Self.cal)
        #expect(goal.kind == .firstSteps)
        let line = BuddyMemory.greeting(buddy: .roo, name: "Sam", records: [], goal: goal, now: Self.now, calendar: Self.cal)
        #expect(line.contains("I'm Roo"))
    }

    @Test func remembersYesterdaysLesson() {
        let r = [PlayRecord(lessonID: Self.song.id, date: Self.day(-1), stars: 3, mode: "teach")]
        let line = BuddyMemory.greeting(buddy: .pip, name: "Sam", records: r, goal: nil, now: Self.now, calendar: Self.cal)
        #expect(line.hasPrefix("Yesterday you learned \(Self.song.title)"))
    }

    @Test func nudgesTowardThreeStars() {
        let r = [PlayRecord(lessonID: Self.song.id, date: Self.day(-1), stars: 2, mode: "teach")]
        let line = BuddyMemory.greeting(buddy: .pip, name: nil, records: r, goal: nil, now: Self.now, calendar: Self.cal)
        #expect(line.contains("2 stars") && line.contains("3"))
    }

    @Test func remembersASquashedBug() {
        let lesson = LessonLibrary.all.first { $0.lessonKind == .song && $0.barCount >= 4 }!
        let id = FixIt.missionID(FixIt.Spot(lessonID: lesson.id, bar: 2))
        let r = [PlayRecord(lessonID: id, date: Self.day(-1), stars: 3, mode: "fixit")]
        let line = BuddyMemory.greeting(buddy: .clyde, name: nil, records: r, goal: nil, now: Self.now, calendar: Self.cal)
        #expect(line.contains("squashed the bug") && line.contains("bar 3") && line.contains("stuck"))
    }

    @Test func missesYouAfterAFewDays() {
        let r = [PlayRecord(lessonID: Self.song.id, date: Self.day(-4), stars: 3, mode: "teach")]
        let line = BuddyMemory.greeting(buddy: .pip, name: "Alex", records: r, goal: nil, now: Self.now, calendar: Self.cal)
        #expect(line.contains("missed you") && line.contains("4 days"))
    }

    @Test func soonestEventIsTheGoalAndBigDayWins() {
        let plan = RecitalPlan(pieceID: Self.song.id, event: "Spring recital", date: Self.day(1), started: Self.day(-10))
        let concert = ConcertPlan(date: Self.day(5), items: [])
        let r = [PlayRecord(lessonID: Self.song.id, date: Self.day(-1), stars: 3, mode: "teach")]
        let goal = BuddyMemory.nextGoal(records: r, recital: (plan, Self.song.title, 0.8), concert: (concert, 2),
                                        now: Self.now, calendar: Self.cal)
        #expect(goal.kind == .recital && goal.daysLeft == 1 && goal.countdown == "Tomorrow")
        let line = BuddyMemory.greeting(buddy: .pip, name: nil, records: r, goal: goal, now: Self.now, calendar: Self.cal)
        #expect(line.contains("tomorrow"))
    }

    @Test func pastOrFarEventsFallBackToTheExamLevel() {
        let past = RecitalPlan(pieceID: Self.song.id, event: "Old recital", date: Self.day(-2), started: Self.day(-30))
        let r = [PlayRecord(lessonID: Self.song.id, date: Self.day(-1), stars: 3, mode: "teach")]
        let goal = BuddyMemory.nextGoal(records: r, recital: (past, Self.song.title, 1), concert: nil, now: Self.now, calendar: Self.cal)
        #expect(goal.kind == .exam && goal.daysLeft == nil)
    }
}

@Suite struct ReminderTests {
    @Test func remindersCountDownToTheRecital() {
        let goal = NextGoal(kind: .recital, title: "Spring recital", detail: "Minuet in G", daysLeft: 3, progress: 0.5)
        #expect(BuddyMemory.reminder(buddy: .pip, name: "Sam", goal: goal, daysAhead: 0).body.contains("3 days"))
        #expect(BuddyMemory.reminder(buddy: .pip, name: "Sam", goal: goal, daysAhead: 2).body.contains("tomorrow"))
        #expect(BuddyMemory.reminder(buddy: .pip, name: "Sam", goal: goal, daysAhead: 3).body.contains("day!"))
        // After the recital: everyday reminders again.
        #expect(!BuddyMemory.reminder(buddy: .pip, name: "Sam", goal: goal, daysAhead: 5).body.contains("recital"))
    }

    @Test func everydayRemindersVary() {
        let bodies = Set((0..<7).map { BuddyMemory.reminder(buddy: .roo, name: "Alex", goal: nil, daysAhead: $0).body })
        #expect(bodies.count == 7)
        #expect(BuddyMemory.reminder(buddy: .roo, name: nil, goal: nil, daysAhead: 0).title == "Roo is at the piano")
    }
}
