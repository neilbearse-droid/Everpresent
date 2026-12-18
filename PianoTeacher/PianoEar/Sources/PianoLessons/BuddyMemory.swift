import Foundation

// The teacher, not the game: what's the next real thing we're working
// toward, and what happened last time we sat at the piano together.
// Pure logic, so it can be tested without the app.

/// The next real-world goal: a recital, a concert, an exam level, or this
/// week's homework when nothing bigger is on the calendar.
public struct NextGoal: Sendable, Equatable {
    public enum Kind: String, Sendable { case recital, concert, exam, homework, firstSteps }
    public var kind: Kind
    /// "Spring recital", "Family Concert", "Preparatory A".
    public var title: String
    /// "Minuet in G", "2 pieces", "Exam ready 60%".
    public var detail: String
    /// Whole days until it happens (0 = today). Nil for goals without a date.
    public var daysLeft: Int?
    /// 0...1, how ready.
    public var progress: Double

    /// "Today!", "Tomorrow", "9 days", or nil.
    public var countdown: String? {
        guard let d = daysLeft else { return nil }
        return d <= 0 ? "Today!" : d == 1 ? "Tomorrow" : "\(d) days"
    }
}

public enum BuddyMemory {
    /// A recital or concert this many days away (or closer) outranks the exam.
    public static let eventHorizonDays = 60

    /// The goal to show at the top of the home screen.
    /// - Parameters:
    ///   - recital: this kid's plan, with the piece's title.
    ///   - concert: the family concert, if this kid is on the programme.
    public static func nextGoal(records: [PlayRecord], recital: (plan: RecitalPlan, pieceTitle: String, progress: Double)?,
                                concert: (plan: ConcertPlan, myPieces: Int)?, now: Date,
                                calendar: Calendar = .current) -> NextGoal {
        let today = calendar.startOfDay(for: now)
        func days(to date: Date) -> Int {
            calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day ?? 0
        }
        var events: [NextGoal] = []
        if let r = recital, r.plan.reflection == nil {
            let d = days(to: r.plan.date)
            if d >= 0 && d <= eventHorizonDays {
                events.append(NextGoal(kind: .recital, title: r.plan.event, detail: r.pieceTitle,
                                       daysLeft: d, progress: min(1, max(0, r.progress))))
            }
        }
        if let c = concert, c.myPieces > 0, !c.plan.isFinished {
            let d = days(to: c.plan.date)
            if d >= 0 && d <= eventHorizonDays {
                events.append(NextGoal(kind: .concert, title: c.plan.title,
                                       detail: c.myPieces == 1 ? "1 piece to play" : "\(c.myPieces) pieces to play",
                                       daysLeft: d, progress: 0))
            }
        }
        if let soonest = events.min(by: { ($0.daysLeft ?? .max) < ($1.daysLeft ?? .max) }) { return soonest }

        let playing = records.filter { $0.mode != "placed" }
        if playing.isEmpty {
            return NextGoal(kind: .firstSteps, title: "Your first lesson", detail: "Meet the keyboard",
                            daysLeft: nil, progress: 0)
        }
        let level = Studio.currentLevel(records)
        let ready = Studio.readiness(level, records: records, calendar: calendar)
        let pct = Int((ready.fraction * 100).rounded())
        return NextGoal(kind: .exam, title: level.name,
                        detail: ready.readyForExam ? "Ready for your mock exam!" : "\(pct)% of the way to the mock exam",
                        daysLeft: nil, progress: ready.fraction)
    }

    /// One line from the buddy that remembers what happened last time.
    public static func greeting(buddy: Buddy, name: String?, records: [PlayRecord], goal: NextGoal?,
                                now: Date, calendar: Calendar = .current) -> String {
        let who = name.map { ", \($0)" } ?? ""
        let today = calendar.startOfDay(for: now)
        let playing = records.filter { $0.mode != "placed" && $0.isPlaying }
        guard let lastDate = playing.map(\.date).max() else {
            return "Hi\(who)! I'm \(buddy.name). Let's find middle C together and play your very first notes."
        }

        // The big day, and the day before, beat everything else.
        if let g = goal, g.kind == .recital || g.kind == .concert, let d = g.daysLeft {
            if d == 0 { return "It's \(g.title) day\(who)! A gentle warm-up, one slow breath, and you're ready. You've got this." }
            if d == 1 { return "\(g.title) is tomorrow! Just one easy run-through today, then rest. You've done the work." }
        }

        let lastDay = calendar.startOfDay(for: lastDate)
        let gap = calendar.dateComponents([.day], from: lastDay, to: today).day ?? 0
        if gap >= 3 {
            return "Hi\(who), I missed you! It's been \(gap) days. Let's warm up gently and see what your fingers remember."
        }

        let playedToday = gap == 0
        // What happened in the last session (today's, or the last day before today).
        let sessionDay = playedToday ? today : lastDay
        let session = playing.filter { calendar.startOfDay(for: $0.date) == sessionDay }.sorted { $0.date > $1.date }
        let when = playedToday ? "Earlier today" : gap == 1 ? "Yesterday" : "Last time"

        // A bug squashed: check it stuck.
        if let squash = session.first(where: { $0.mode == "fixit" && $0.stars >= 3 }),
           let title = FixIt.missionLesson(squash.lessonID)?.title {
            return playedToday
                ? "You squashed the bug in \(title) today! That's how real pianists practise."
                : "\(when) you squashed the bug in \(title). Let's see if it stuck."
        }
        // A mock recital or a polished piece.
        if let perf = session.first(where: { $0.mode == "recital" && $0.stars >= 2 }), let title = pieceTitle(perf.lessonID) {
            return "\(when) you played \(title) all the way through for the audience. Bravo! Let's keep it shining."
        }
        // A new lesson learned: play it again so it sticks.
        if let learned = session.first(where: { ($0.mode == "teach" || $0.mode == nil) && $0.stars > 0 }),
           let title = pieceTitle(learned.lessonID) {
            if learned.stars < 3 {
                return "\(when) \(title) got \(learned.stars) star\(learned.stars == 1 ? "" : "s"). One more go could make it 3."
            }
            return playedToday
                ? "You learned \(title) today. Come back tomorrow and we'll play it again so it sticks."
                : "\(when) you learned \(title). Today we'll play it again so it really sticks."
        }
        if playedToday {
            return "Back for more\(who)? I love it. Pick up where we left off."
        }
        if let g = goal, let d = g.daysLeft, g.kind == .recital || g.kind == .concert {
            return "\(d) days until \(g.title). A little every day is the secret."
        }
        return "Welcome back\(who)! Ready when you are."
    }

    /// A practice reminder for a day `daysAhead` from now (0 = today), in
    /// the buddy's voice. Counts the goal down; varies by day so it never
    /// reads like a nag.
    public static func reminder(buddy: Buddy, name: String?, goal: NextGoal?, daysAhead: Int) -> (title: String, body: String) {
        let who = name ?? "friend"
        let title = "\(buddy.name) is at the piano"
        if let g = goal, let d = g.daysLeft.map({ $0 - daysAhead }), d >= 0,
           g.kind == .recital || g.kind == .concert {
            switch d {
            case 0: return (title, "It's \(g.title) day! A gentle warm-up and one slow breath. You're ready, \(who).")
            case 1: return (title, "\(g.title) is tomorrow. One easy run-through today, then rest.")
            default: return (title, "\(d) days to \(g.title). Ten minutes today keeps \(g.detail) shining.")
            }
        }
        let lines = [
            "Ten minutes of piano today, \(who)? I've got a warm-up ready.",
            "Your fingers remember more when you play a little every day. Come say hi!",
            "I learned a new joke… just kidding, I learned a new warm-up. Want to try it?",
            "Today's practice is ready: something new, something old, and something fun.",
            "A tiny bit of practice beats a big bit once a week. See you at the piano?",
            "Your piano misses you, \(who). So do I!",
            "Quick one today? Even five minutes counts.",
        ]
        let seed = (daysAhead + who.count) % lines.count
        return (title, lines[seed])
    }

    /// A course song, a lesson, or one of my pieces, by title. Nil for
    /// drills and other behind-the-scenes ids.
    static func pieceTitle(_ id: String) -> String? {
        if id.hasPrefix(MyPieces.idPrefix) { return MyPieces.shared.lesson(id)?.title }
        return LessonLibrary.all.first { $0.id == id }?.title
    }
}
