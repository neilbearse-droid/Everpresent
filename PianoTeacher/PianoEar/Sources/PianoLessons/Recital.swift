import Foundation

// Recital Prep: a kid picks the piece they're performing and the date, and
// the buddy builds a rehearsal plan to have it ready, with a countdown and
// a lot of encouragement. Pure logic; the app draws it.
//
// The plan follows what good teachers do before a performance:
// 1. Learn it in sections, hands separately first, then together.
// 2. Slow practice until it's steady (half speed).
// 3. Build the speed in steps (75%, then full speed), with extra work on
//    the trickiest section.
// 4. Practise *performing*: mock recitals that start with a bow and don't
//    stop for slips, and "start anywhere" drills so a slip on stage never
//    means starting over.
// 5. Taper: an easy day before, calm breathing on the day.
//
// The plan adapts: each day's tasks come from how far the kid has really
// got, and the countdown says whether they're on track for the date.

/// One recital: the piece, the date, and how it went.
public struct RecitalPlan: Codable, Sendable, Equatable {
    public var pieceID: String
    /// What it's called, e.g. "Spring recital".
    public var event: String
    /// The day of the recital.
    public var date: Date
    /// When the plan was made.
    public var started: Date
    /// After the recital: how it went (a `Recital.Reflection` raw value).
    public var reflection: String?

    public init(pieceID: String, event: String, date: Date, started: Date, reflection: String? = nil) {
        self.pieceID = pieceID; self.event = event; self.date = date
        self.started = started; self.reflection = reflection
    }
}

public enum Recital {
    // MARK: Sections

    /// A few bars of the piece, practised on their own.
    public struct Section: Sendable, Equatable, Identifiable {
        public var index: Int
        public var startBar: Int
        public var endBar: Int
        public var id: String { "\(index)" }
        /// "Section A", "Section B"…
        public var name: String { "Section \(Recital.letter(index))" }
        /// "bars 5–8".
        public var bars: String { startBar + 1 == endBar ? "bar \(endBar)" : "bars \(startBar + 1)–\(endBar)" }
    }

    static func letter(_ i: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return i < letters.count ? String(letters[i]) : "\(i + 1)"
    }

    /// The piece cut into sections of four bars (two for short pieces).
    /// A short or silent last section joins the one before.
    public static func sections(of piece: Lesson) -> [Section] {
        let bars = max(1, piece.barCount)
        let size = bars <= 8 ? 2 : 4
        var out: [Section] = []
        var start = 0
        while start < bars {
            let end = min(bars, start + size)
            out.append(Section(index: out.count, startBar: start, endBar: end))
            start = end
        }
        // Merge a section with no notes (or a lone last bar) into the previous one.
        var merged: [Section] = []
        for s in out {
            let notes = slice(piece, s, hand: .both)?.events.contains { !$0.isRest } ?? false
            if !merged.isEmpty, !notes || (s.endBar - s.startBar == 1 && size > 1) {
                merged[merged.count - 1].endBar = s.endBar
            } else {
                merged.append(s)
            }
        }
        for i in merged.indices { merged[i].index = i }
        return merged
    }

    /// The lesson id for practising one section with one hand (or both).
    public static func sectionID(_ pieceID: String, _ s: Section, hand: Hand) -> String {
        let h = hand == .left ? "l" : (hand == .right ? "r" : "b")
        return "sec:\(pieceID)~\(s.startBar)~\(s.endBar)~\(h)"
    }

    /// Rebuilds a section lesson from its id.
    public static func sectionLesson(_ id: String) -> Lesson? {
        guard id.hasPrefix("sec:") else { return nil }
        let parts = id.dropFirst(4).split(separator: "~").map(String.init)
        guard parts.count == 4, let start = Int(parts[1]), let end = Int(parts[2]),
              let piece = LessonLibrary.lesson(parts[0]) else { return nil }
        let hand: Hand = parts[3] == "l" ? .left : (parts[3] == "r" ? .right : .both)
        let all = sections(of: piece)
        let index = all.firstIndex { $0.startBar == start } ?? 0
        let s = Section(index: index, startBar: start, endBar: end)
        guard var lesson = slice(piece, s, hand: hand) else { return nil }
        lesson.id = id
        let handName = piece.hands != .both ? "" : (hand == .left ? " · left hand" : (hand == .right ? " · right hand" : " · hands together"))
        lesson.title = "\(piece.title): \(s.name)\(handName)"
        lesson.summary = "\(s.name), \(s.bars)"
        return lesson
    }

    static func slice(_ piece: Lesson, _ s: Section, hand: Hand) -> Lesson? {
        let bpb = piece.beatsPerBar
        var lesson = Teacher.slice(piece, from: Double(s.startBar) * bpb, to: Double(s.endBar) * bpb)
        if hand != .both {
            lesson.events = lesson.events.filter { $0.hand == hand }
            lesson.hands = hand
        }
        guard lesson.events.contains(where: { !$0.isRest }) else { return nil }
        return lesson
    }

    // MARK: Progress

    public enum Phase: Int, Sendable, Comparable, CaseIterable {
        case learn, slow, build, full, perform, taper, showDay, done

        public static func < (a: Phase, b: Phase) -> Bool { a.rawValue < b.rawValue }

        public var title: String {
            switch self {
            case .learn: "Learn the notes"
            case .slow: "Slow and steady"
            case .build: "Build the speed"
            case .full: "Full speed"
            case .perform: "Performance practice"
            case .taper: "Rest and polish"
            case .showDay: "Show day!"
            case .done: "Done!"
            }
        }
        public var symbol: String {
            switch self {
            case .learn: "book.fill"
            case .slow: "tortoise.fill"
            case .build: "gauge.with.dots.needle.33percent"
            case .full: "hare.fill"
            case .perform: "music.mic"
            case .taper: "moon.stars.fill"
            case .showDay: "star.fill"
            case .done: "trophy.fill"
            }
        }
    }

    /// How far the kid has really got with the piece.
    public struct Progress: Sendable, Equatable {
        public var sectionsLearned: Int
        public var sectionCount: Int
        /// Best Play-mode stars for the whole piece at 50, 75 and 100%.
        public var best50 = 0, best75 = 0, best100 = 0
        /// Days with a good mock recital (two stars or more).
        public var goodPerformances = 0
        /// Weakest section (fewest stars at the current working speed).
        public var trickySection: Int?

        public static let performancesNeeded = 3

        /// The stage the work has reached (learn … perform).
        public var phase: Phase {
            if sectionsLearned < sectionCount { return .learn }
            if max(best50, best75, best100) < 2 { return .slow }
            if max(best75, best100) < 2 { return .build }
            if best100 < 2 { return .full }
            return .perform
        }
        /// Ready for the stage: full speed and three good mock recitals.
        public var ready: Bool { best100 >= 2 && goodPerformances >= Self.performancesNeeded }

        /// 0…1, for the progress ring.
        public var fraction: Double {
            let learn = Double(sectionsLearned) / Double(max(1, sectionCount))
            let steps = [learn, best50 >= 2 || best75 >= 2 || best100 >= 2 ? 1 : 0,
                         best75 >= 2 || best100 >= 2 ? 1 : 0, best100 >= 2 ? 1 : 0,
                         Double(min(goodPerformances, Self.performancesNeeded)) / Double(Self.performancesNeeded)]
            return steps.reduce(0, +) / Double(steps.count)
        }
    }

    public static func progress(_ plan: RecitalPlan, records: [PlayRecord], calendar: Calendar = .current) -> Progress? {
        guard let piece = LessonLibrary.lesson(plan.pieceID) else { return nil }
        let secs = sections(of: piece)
        let mine = records.filter { $0.date >= plan.started.addingTimeInterval(-86_400 * 30) }
        func learned(_ id: String) -> Bool {
            mine.contains { $0.lessonID == id && ($0.mode == nil || $0.mode == "teach") && $0.stars > 0 }
        }
        func bestPlay(_ id: String, atLeast tempo: Int) -> Int {
            mine.filter { $0.lessonID == id && ($0.mode == "play" || $0.mode == "recital") && ($0.tempoPercent ?? 100) >= tempo }
                .map(\.stars).max() ?? 0
        }
        let pieceLearned = learned(plan.pieceID) || bestPlay(plan.pieceID, atLeast: 50) >= 2
        let done = secs.filter { s in
            pieceLearned || learned(sectionID(plan.pieceID, s, hand: .both))
                || (piece.hands != .both && learned(sectionID(plan.pieceID, s, hand: piece.hands)))
        }.count
        var p = Progress(sectionsLearned: done, sectionCount: secs.count)
        p.best50 = bestPlay(plan.pieceID, atLeast: 50)
        p.best75 = bestPlay(plan.pieceID, atLeast: 75)
        p.best100 = bestPlay(plan.pieceID, atLeast: 100)
        p.goodPerformances = Set(mine.filter { $0.lessonID == plan.pieceID && $0.mode == "recital" && $0.stars >= 2
            && ($0.tempoPercent ?? 100) >= 75 }.map { calendar.startOfDay(for: $0.date) }).count

        // Tricky section: fewest stars in Play mode at the working speed,
        // then fewest attempts that went well.
        let working = p.best100 >= 2 ? 100 : (p.best75 >= 2 ? 75 : 50)
        var worst: (Int, Int)?
        for s in secs {
            let id = sectionID(plan.pieceID, s, hand: .both)
            let stars = bestPlay(id, atLeast: working)
            if worst == nil || stars < worst!.1 { worst = (s.index, stars) }
        }
        p.trickySection = worst?.0
        return p
    }

    // MARK: The calendar

    public static func daysLeft(_ plan: RecitalPlan, now: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: plan.date)).day ?? 0
    }

    /// Where the work should be by today, to be ready in time.
    public static func targetPhase(_ plan: RecitalPlan, now: Date, calendar: Calendar = .current) -> Phase {
        let left = daysLeft(plan, now: now, calendar: calendar)
        if left < 0 { return .done }
        if left == 0 { return .showDay }
        if left == 1 { return .taper }
        let total = max(1, calendar.dateComponents([.day], from: calendar.startOfDay(for: plan.started),
                                                     to: calendar.startOfDay(for: plan.date)).day ?? 1)
        // The working days end the day before the taper day.
        let elapsed = Double(total - left) / Double(max(1, total - 1))
        switch elapsed {
        case ..<0.3: return .learn
        case ..<0.5: return .slow
        case ..<0.65: return .build
        case ..<0.8: return .full
        default: return .perform
        }
    }

    /// A checkpoint on the way, with the date it's due.
    public struct Milestone: Sendable, Equatable, Identifiable {
        public var phase: Phase
        public var title: String
        public var due: Date
        public var met: Bool
        public var id: Int { phase.rawValue }
    }

    public static func milestones(_ plan: RecitalPlan, progress p: Progress, calendar: Calendar = .current) -> [Milestone] {
        let start = calendar.startOfDay(for: plan.started)
        let total = max(1, calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: plan.date)).day ?? 1)
        func due(_ f: Double) -> Date {
            calendar.date(byAdding: .day, value: min(total - 1, max(0, Int((Double(total - 1) * f).rounded(.down)))), to: start)!
        }
        return [
            Milestone(phase: .learn, title: "All the notes learned", due: due(0.3), met: p.phase > .learn),
            Milestone(phase: .slow, title: "Steady at half speed", due: due(0.5), met: p.phase > .slow),
            Milestone(phase: .build, title: "Smooth at 75%", due: due(0.65), met: p.phase > .build),
            Milestone(phase: .full, title: "Full speed", due: due(0.8), met: p.phase > .full),
            Milestone(phase: .perform, title: "\(Progress.performancesNeeded) mock recitals", due: due(1), met: p.ready),
        ]
    }

    // MARK: Today's rehearsal

    public struct Task: Sendable, Equatable, Identifiable {
        public var title: String
        public var detail: String
        public var minutes: Int
        public var symbol: String
        public var action: Studio.PracticeItem.Action
        public var done: Bool
        public var id: String { "\(title)-\(action)" }
    }

    public static func today(_ plan: RecitalPlan, records: [PlayRecord], now: Date,
                             calendar: Calendar = .current) -> [Task] {
        let today = calendar.startOfDay(for: now)
        // Today's plan is set by what was done before today, so it doesn't
        // change under the kid's fingers as they tick things off.
        let before = records.filter { calendar.startOfDay(for: $0.date) < today }
        guard let piece = LessonLibrary.lesson(plan.pieceID),
              let p = progress(plan, records: before, calendar: calendar) else { return [] }
        let secs = sections(of: piece)
        let todays = records.filter { calendar.startOfDay(for: $0.date) == today }
        let left = daysLeft(plan, now: now, calendar: calendar)
        let day = Studio.dayKey(now, calendar: calendar)
        let twoHands = piece.hands == .both

        func done(_ a: Studio.PracticeItem.Action) -> Bool {
            switch a {
            case .learn(let id): todays.contains { $0.lessonID == id && $0.mode == nil && $0.stars > 0 }
            case .teach(let id): todays.contains { $0.lessonID == id && $0.mode == "teach" }
            case .play(let id, let t): todays.contains { $0.lessonID == id && $0.mode == "play" && ($0.tempoPercent ?? 100) >= t }
            case .perform(let id, let t): todays.contains { $0.lessonID == id && $0.mode == "recital" && ($0.tempoPercent ?? 100) >= t }
            case .breathe: todays.contains { $0.lessonID == "breathe" }
            case .drill(let id), .fixIt(let id): todays.contains { $0.lessonID == id }
            case .songBook, .arcade: false
            }
        }
        var tasks: [Task] = []
        func add(_ title: String, _ detail: String, _ minutes: Int, _ symbol: String, _ a: Studio.PracticeItem.Action) {
            tasks.append(Task(title: title, detail: detail, minutes: minutes, symbol: symbol, action: a, done: done(a)))
        }
        func sec(_ s: Section, _ h: Hand) -> String { sectionID(plan.pieceID, s, hand: h) }
        let tricky = p.trickySection.flatMap { i in secs.first { $0.index == i } } ?? secs.first
        // A comfortable speed for performing: the fastest one that went well.
        let comfortable = p.best100 >= 2 ? 100 : (p.best75 >= 2 ? 75 : 50)
        // "Start anywhere": a different section each day.
        let anywhere = secs.isEmpty ? nil : secs[Int(Studio.seed(day + "anywhere") % UInt64(secs.count))]

        switch left {
        case ..<0:
            return []
        case 0:
            add("Calm breathing", "One minute: breathe in for 4, out for 6. Nerves turn into energy.", 1, "wind", .breathe)
            if let first = secs.first {
                add("Gentle warm-up", "\(first.name) at half speed. Just wake the fingers up.", 1, "hand.raised.fingers.spread.fill",
                    .play(sec(first, .both), 50))
            }
            return tasks
        case 1:
            add("One easy run", "The whole piece at 75%. Easy and relaxed, no pressure.", 3, "music.note", .play(plan.pieceID, 75))
            add("Calm breathing", "Practise the breathing you'll use before you play.", 1, "wind", .breathe)
            return tasks
        default: break
        }

        switch p.phase {
        case .learn:
            // The next one or two sections not learned yet: hands separately, then together.
            // Same 30-day window as `progress`, so the two agree on what's learned.
            let window = plan.started.addingTimeInterval(-86_400 * 30)
            let learnedIDs = Set(before.filter {
                $0.date >= window && ($0.mode == nil || $0.mode == "teach") && $0.stars > 0
            }.map(\.lessonID))
            var added = 0
            for s in secs where added < 2 {
                let together = sec(s, twoHands ? .both : piece.hands)
                if learnedIDs.contains(together) { continue }
                if twoHands {
                    for h in [Hand.right, .left] where slice(piece, s, hand: h) != nil {
                        add("\(s.name): \(h == .right ? "right" : "left") hand", "\(s.bars.capitalized). The music waits for you.", 2,
                            h == .right ? "hand.point.right.fill" : "hand.point.left.fill", .learn(sec(s, h)))
                    }
                }
                add("\(s.name)\(twoHands ? ": hands together" : "")", "\(s.bars.capitalized). Slow is smooth, smooth is fast.", 2,
                    "hands.clap.fill", .learn(together))
                added += 1
            }
            let whole: Hand = twoHands ? .both : piece.hands
            if let prev = secs.last(where: { learnedIDs.contains(sec($0, whole)) }) {
                add("Review \(prev.name)", "Yesterday's section, to keep it in your fingers.", 1, "arrow.triangle.2.circlepath",
                    .learn(sec(prev, twoHands ? .both : piece.hands)))
            }
        case .slow:
            if let t = tricky {
                add("\(t.name) at half speed", "Your trickiest spot. Slow enough to get every note.", 2, "tortoise.fill", .play(sec(t, .both), 50))
            }
            add("Whole piece at half speed", "Follow the line. Steady beats fast.", 3, "tortoise.fill", .play(plan.pieceID, 50))
            if let a = anywhere {
                add("Start anywhere: \(a.name)", "Start from \(a.bars), like you would if you slipped on stage.", 1, "arrow.uturn.right",
                    .learn(sec(a, .both)))
            }
        case .build:
            if let t = tricky {
                add("\(t.name) at 75%", "Your trickiest spot, a bit faster.", 2, "gauge.with.dots.needle.33percent", .play(sec(t, .both), 75))
            }
            add("Whole piece at 75%", "Nearly there. Keep it even.", 3, "gauge.with.dots.needle.67percent", .play(plan.pieceID, 75))
            if let a = anywhere {
                add("Start anywhere: \(a.name)", "Jump in at \(a.bars) without a run-up.", 1, "arrow.uturn.right", .play(sec(a, .both), 75))
            }
        case .full, .perform, .taper, .showDay, .done:
            if let t = tricky {
                add("\(t.name) at full speed", "Warm up on your trickiest spot.", 2, "hare.fill", .play(sec(t, .both), 100))
            }
            if p.phase == .full {
                add("Whole piece at full speed", "Performance speed! Breathe and keep going.", 3, "hare.fill", .play(plan.pieceID, 100))
            }
            if let a = anywhere {
                add("Start anywhere: \(a.name)", "Jump in at \(a.bars). If you slip on stage, this is where you'd pick up.", 1,
                    "arrow.uturn.right", .play(sec(a, .both), 100))
            }
        }

        // Performance practice once they can play it through, and in the last
        // few days whatever happens (at a speed they can control).
        if p.phase >= .full || left <= 4 {
            let tempo = p.phase >= .perform ? 100 : comfortable
            add("Mock recital", "Bow, sit, breathe, play it all the way through. Don't stop for slips!", 4,
                "music.mic", .perform(plan.pieceID, tempo))
        }
        return tasks
    }

    // MARK: The buddy's pep talk

    /// Something encouraging for today, from the buddy.
    public static func pepTalk(_ plan: RecitalPlan, progress p: Progress, now: Date, calendar: Calendar = .current) -> String {
        let left = daysLeft(plan, now: now, calendar: calendar)
        let behind = p.phase < targetPhase(plan, now: now, calendar: calendar) && left > 1
        let day = Studio.dayKey(now, calendar: calendar)
        func pick(_ lines: [String]) -> String { lines[Int(Studio.seed(day + plan.pieceID) % UInt64(lines.count))] }

        if left < 0 {
            return plan.reflection == nil ? "You did it! You stood up and performed. How did it go?" : "So proud of you. What shall we learn next?"
        }
        if left == 0 {
            return pick([
                "Today's the day! You've practised this so many times. Your fingers know the way.",
                "You're going to be great. Deep breath, smile, and enjoy it. It's your music now.",
                "If you slip, keep going. Nobody in the audience knows the piece like you do.",
            ])
        }
        if left == 1 {
            return pick([
                "Tomorrow's the big day! Just one easy run today, then rest. You're ready.",
                "Get a good sleep tonight. Your brain keeps practising while you sleep.",
            ])
        }
        if p.ready {
            return pick([
                "You're ready. Now we keep it fresh, and enjoy playing it.",
                "Recital-ready! Every mock recital makes the real one feel easier.",
                "You sound like a performer. Keep bowing, keep smiling.",
            ])
        }
        if behind {
            return pick([
                "We're a little behind, but that's okay. Let's do today's plan and catch up together.",
                "A few minutes every day beats one long session. Let's get today's done!",
                "Don't worry about the date. Focus on today's two little jobs. We've got this.",
            ])
        }
        switch p.phase {
        case .learn:
            return pick([
                "Every great performance starts with learning a few bars at a time.",
                "Hands separately first. That's how the pros do it.",
                "Small sections, learned well. You'll be amazed how fast it comes together.",
            ])
        case .slow:
            return pick([
                "Slow practice is secret practice. It's how fingers learn to be fast.",
                "If you can play it slowly, you can play it. Speed comes next.",
            ])
        case .build:
            return pick([
                "Faster every day, but only as fast as you can keep it smooth.",
                "Look at you go! 75% today, full speed soon.",
            ])
        default:
            return pick([
                "Practise performing, not just playing: bow, breathe, and never stop for a slip.",
                "Play it for someone today, even a stuffed animal. Audiences get easier every time.",
                "You're going to be great. I can hear it already.",
            ])
        }
    }

    /// How it went, after the recital.
    public enum Reflection: String, CaseIterable, Sendable {
        case great, slips, nervous

        public var title: String {
            switch self {
            case .great: "It went great!"
            case .slips: "A few slips, but I kept going"
            case .nervous: "I was really nervous"
            }
        }
        public var reply: String {
            switch self {
            case .great: "Yes!! All that rehearsing paid off. You should be really proud."
            case .slips: "Keeping going after a slip is the hardest skill in music, and you did it. That's what real performers do."
            case .nervous: "Everyone gets nervous, even famous pianists. You were brave enough to play anyway, and that's what counts."
            }
        }
    }
}
