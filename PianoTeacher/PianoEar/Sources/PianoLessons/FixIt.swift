import Foundation

// Fix-it Missions: the app remembers where each kid keeps slipping, across
// every lesson, and turns the worst spot into a one-minute mission: play
// that bar three times perfectly in a row. This is the core of deliberate
// practice: isolate the exact trouble spot and repeat it *correctly*,
// instead of replaying the whole piece and practising the mistake.

public enum FixIt {
    /// A bar of a piece.
    public struct Spot: Hashable, Sendable, Codable {
        public var lessonID: String
        public var bar: Int     // 0-based
        public init(lessonID: String, bar: Int) { self.lessonID = lessonID; self.bar = bar }
    }

    /// Runs in a row with no mistakes to squash a bug.
    public static let cleanRunsNeeded = 3
    /// XP for squashing one.
    public static let xp = 15
    /// How far back slips count.
    static let window: TimeInterval = 21 * 86_400

    // MARK: Where a slip happened

    /// The piece and bar a step of `lesson` belongs to. Works for whole
    /// pieces, recital sections and the teacher's phrases; nil for drills,
    /// sight reading and missions (those aren't pieces to fix).
    public static func locate(_ lesson: Lesson, beat: Double) -> Spot? {
        let bpb = lesson.beatsPerBar
        let id = lesson.id
        if id.hasPrefix("fix:") || id.hasPrefix(Duets.prefix) || id.hasPrefix("tech-") || id.hasPrefix("sight-") || id.hasPrefix("drill-") { return nil }
        if id.contains("!") || id.contains("?") || id.contains("#") { return nil }   // spot drills, duets, single notes
        if id.hasPrefix("sec:") {
            let parts = id.dropFirst(4).split(separator: "~").map(String.init)
            guard parts.count == 4, let start = Int(parts[1]) else { return nil }
            return spot(parts[0], bar: start + Int((beat / bpb + 1e-9).rounded(.down)))
        }
        if let at = id.firstIndex(of: "@") {
            guard let offset = Double(id[id.index(after: at)...]) else { return nil }
            return spot(String(id[..<at]), bar: Int(((offset + beat) / bpb + 1e-9).rounded(.down)))
        }
        return spot(id, bar: Int((beat / bpb + 1e-9).rounded(.down)))
    }

    private static func spot(_ pieceID: String, bar: Int) -> Spot? {
        guard let piece = LessonLibrary.lesson(pieceID), piece.lessonKind == .song, bar >= 0, bar < max(1, piece.barCount)
        else { return nil }
        return Spot(lessonID: pieceID, bar: bar)
    }

    // MARK: Storing slips with a result

    /// "piece|bar;piece|bar" (how a result stores its slips).
    public static func encode(_ spots: [Spot]) -> String {
        spots.map { "\($0.lessonID)|\($0.bar)" }.joined(separator: ";")
    }
    public static func decode(_ text: String) -> [Spot] {
        text.split(separator: ";").compactMap { item in
            let p = item.split(separator: "|")
            guard p.count == 2, let bar = Int(p[1]) else { return nil }
            return Spot(lessonID: String(p[0]), bar: bar)
        }
    }

    // MARK: Bugs

    public struct Bug: Sendable, Equatable, Identifiable {
        public var spot: Spot
        /// Slips since it was last squashed (in the last three weeks).
        public var slips: Int
        /// Different days it went wrong on.
        public var days: Int
        public var lastSlip: Date?
        /// When it was squashed (for the trophy case).
        public var squashedAt: Date?
        public var id: String { FixIt.missionID(spot) }

        public var pieceTitle: String { LessonLibrary.lesson(spot.lessonID)?.title ?? spot.lessonID }
        public var title: String { "\(pieceTitle), bar \(spot.bar + 1)" }
    }

    public struct Board: Sendable, Equatable {
        /// Worst first.
        public var open: [Bug]
        /// Most recent first.
        public var squashed: [Bug]
    }

    /// Which spots are bugs right now: three slips, or two on different
    /// days, since the spot was last squashed.
    public static func board(_ records: [PlayRecord], now: Date, calendar: Calendar = .current) -> Board {
        var squashedAt: [Spot: Date] = [:]
        for r in records where r.mode == "fixit" && r.stars >= 3 {
            if let s = spot(fromMission: r.lessonID) { squashedAt[s] = max(squashedAt[s] ?? .distantPast, r.date) }
        }
        var slips: [Spot: [Date]] = [:]
        for r in records where now.timeIntervalSince(r.date) <= window {
            for s in r.slips where r.date > (squashedAt[s] ?? .distantPast) { slips[s, default: []].append(r.date) }
        }
        var open: [Bug] = []
        for (s, dates) in slips {
            let days = Set(dates.map { calendar.startOfDay(for: $0) }).count
            guard dates.count >= 3 || days >= 2 else { continue }
            open.append(Bug(spot: s, slips: dates.count, days: days, lastSlip: dates.max(), squashedAt: squashedAt[s]))
        }
        // Worst: most slips, recent ones counting double.
        func weight(_ b: Bug) -> Double {
            (slips[b.spot] ?? []).map { now.timeIntervalSince($0) < 3 * 86_400 ? 2.0 : 1.0 }.reduce(0, +)
        }
        open.sort { (weight($0), $1.spot.lessonID, $1.spot.bar) > (weight($1), $0.spot.lessonID, $0.spot.bar) }
        let openSpots = Set(open.map(\.spot))
        let squashed = squashedAt.filter { !openSpots.contains($0.key) }
            .map { Bug(spot: $0.key, slips: 0, days: 0, lastSlip: nil, squashedAt: $0.value) }
            .sorted { ($0.squashedAt ?? .distantPast) > ($1.squashedAt ?? .distantPast) }
        return Board(open: open, squashed: squashed)
    }

    // MARK: Missions

    public static func missionID(_ s: Spot) -> String { "fix:\(s.lessonID)~\(s.bar)" }

    public static func spot(fromMission id: String) -> Spot? {
        guard id.hasPrefix("fix:") else { return nil }
        let body = id.dropFirst(4)
        guard let tilde = body.lastIndex(of: "~"), let bar = Int(body[body.index(after: tilde)...]) else { return nil }
        return Spot(lessonID: String(body[..<tilde]), bar: bar)
    }

    /// The mission: the bar that keeps going wrong, with the bar before it
    /// when it's short (the trouble is often the move into it).
    public static func missionLesson(_ id: String) -> Lesson? {
        guard let s = spot(fromMission: id), let piece = LessonLibrary.lesson(s.lessonID) else { return nil }
        let bpb = piece.beatsPerBar
        var from = s.bar, to = s.bar + 1
        func make() -> Lesson { Teacher.slice(piece, from: Double(from) * bpb, to: Double(to) * bpb) }
        var lesson = make()
        if WaitModeSession.steps(for: lesson).count < 3, from > 0 { from -= 1; lesson = make() }
        if WaitModeSession.steps(for: lesson).count < 3, to < piece.barCount { to += 1; lesson = make() }
        guard !WaitModeSession.steps(for: lesson).isEmpty else { return nil }
        lesson.id = id
        lesson.title = "\(piece.title): bar \(s.bar + 1)"
        lesson.summary = from == s.bar && to == s.bar + 1 ? "Bar \(s.bar + 1)" : "Bars \(from + 1)–\(to)"
        return lesson
    }

    /// What the buddy says about a bug.
    public static func pitch(_ bug: Bug) -> String {
        bug.slips >= 5
            ? "Bar \(bug.spot.bar + 1) of \(bug.pieceTitle) has tripped you up \(bug.slips) times. Let's squash that bug for good!"
            : "I noticed bar \(bug.spot.bar + 1) of \(bug.pieceTitle) is a bit tricky. Three perfect times in a row and it's fixed."
    }

    /// Encouragement as the clean runs build up.
    public static func streakLine(_ runs: Int) -> String {
        switch runs {
        case 0: "Nice and slow. Slow is smooth, smooth is fast."
        case 1: "One perfect! Two more in a row."
        case 2: "Two in a row! One more and it's squashed."
        default: "Squashed! 🐞 Your fingers know it now."
        }
    }
}
