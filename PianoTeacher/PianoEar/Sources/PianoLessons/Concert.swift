import Foundation

// Family Concert Night and the weekly report for the real piano teacher.
// Both only read what the kids have already done.

public struct ConcertPlan: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var performerID: String
        public var performer: String
        public var pieceID: String
        public var pieceTitle: String
        /// "Ludwig van Beethoven", "Traditional" (from the history cards).
        public var composer: String?
        public var played = false

        public init(id: String = UUID().uuidString, performerID: String, performer: String, pieceID: String,
                    pieceTitle: String, composer: String? = nil, played: Bool = false) {
            self.id = id; self.performerID = performerID; self.performer = performer; self.pieceID = pieceID
            self.pieceTitle = pieceTitle; self.composer = composer; self.played = played
        }
    }

    public var title: String
    public var date: Date
    public var items: [Item]

    public init(title: String = "Family Concert", date: Date, items: [Item]) {
        self.title = title; self.date = date; self.items = items
    }

    public var next: Item? { items.first { !$0.played } }
    public var isFinished: Bool { !items.isEmpty && items.allSatisfy(\.played) }
}

public enum Concert {
    /// The pieces a kid is most ready to perform, best first: polished at
    /// full speed, then steady at 75%, then songs they've learned.
    public static func suggestions(_ records: [PlayRecord], limit: Int = 4) -> [String] {
        let progress = Studio.progress(records)
        func rank(_ id: String) -> Int {
            guard let p = progress[id] else { return 0 }
            return p.polished ? 3 : p.steady ? 2 : p.learned ? 1 : 0
        }
        let candidates = progress.keys.filter { id in
            rank(id) > 0 && (LessonLibrary.lesson(id).map { $0.kind == .song } ?? id.hasPrefix(MyPieces.idPrefix))
        }
        return candidates.sorted {
            (rank($0), progress[$0]?.lastPlayed ?? .distantPast) > (rank($1), progress[$1]?.lastPlayed ?? .distantPast)
        }.prefix(limit).map { $0 }
    }

    /// A running order: performers take turns, each kid's best piece last
    /// (a strong finish), and the youngest-first order the family chose.
    public static func programme(_ performers: [(id: String, name: String, pieces: [String])]) -> [ConcertPlan.Item] {
        var queues = performers.map { p in (p, Array(p.pieces.reversed())) }   // best piece played last
        var out: [ConcertPlan.Item] = []
        while queues.contains(where: { !$0.1.isEmpty }) {
            for i in queues.indices where !queues[i].1.isEmpty {
                let pieceID = queues[i].1.removeFirst()
                let p = queues[i].0
                out.append(ConcertPlan.Item(performerID: p.id, performer: p.name, pieceID: pieceID,
                                            pieceTitle: LessonLibrary.lesson(pieceID)?.title ?? pieceID,
                                            composer: composer(of: pieceID)))
            }
        }
        return out
    }

    public static func composer(of lessonID: String) -> String? {
        if lessonID.hasPrefix(MyPieces.idPrefix) { return nil }
        guard let s = MusicHistory.story(forLesson: lessonID) else { return nil }
        // Folk tunes' stories are named after the song itself: no composer to credit.
        let title = LessonLibrary.lesson(lessonID)?.title ?? ""
        if s.name.isEmpty || title.localizedCaseInsensitiveContains(s.name) || s.name.localizedCaseInsensitiveContains(title) {
            return nil
        }
        return s.name
    }

    /// The printed programme, as plain lines.
    public static func programmeLines(_ plan: ConcertPlan) -> [String] {
        plan.items.enumerated().map { i, item in
            "\(i + 1). \(item.pieceTitle)\(item.composer.map { " (\($0))" } ?? "") · \(item.performer)"
        }
    }
}

/// One page for the kids' real piano teacher: what happened this week.
public struct TeacherReport: Sendable, Equatable {
    public struct Piece: Sendable, Equatable {
        public var title: String
        public var times: Int
        public var bestStars: Int
        /// Best Play-mode speed with two stars or more (nil: Learn mode only).
        public var speed: Int?
    }

    public var name: String
    public var from: Date
    public var to: Date
    public var level: ExamLevel
    /// Minutes per day, oldest first (7 days).
    public var minutes: [Int]
    public var pieces: [Piece]
    public var troubleSpots: [String]
    public var fixedSpots: [String]
    public var mockRecitals: [String]
    public var theory: [String]
    public var dynamics: [String]
    public var newSkills: [String]
    /// Mistake patterns the Pattern Coach has noticed, and clear strengths.
    public var patterns: [String] = []
    public var strengths: [String] = []

    public var totalMinutes: Int { minutes.reduce(0, +) }
    public var daysPractised: Int { minutes.filter { $0 > 0 }.count }

    public static func build(name: String, records: [PlayRecord], practice: [(date: Date, seconds: Double)],
                             skills: [SkillAttempt] = [], now: Date, calendar: Calendar = .current) -> TeacherReport {
        let today = calendar.startOfDay(for: now)
        let from = calendar.date(byAdding: .day, value: -6, to: today)!
        let week = records.filter { $0.date >= from && $0.date <= now }
        let byDay = PracticeStats.secondsByDay(practice, calendar: calendar)
        let minutes = (0..<7).map { d -> Int in
            let day = calendar.date(byAdding: .day, value: d, to: from)!
            return Int(((byDay[day] ?? 0) / 60).rounded())
        }

        // Pieces: songs and the family's own pieces, most played first.
        var pieces: [String: Piece] = [:]
        for r in week {
            let id = r.lessonID
            guard let lesson = LessonLibrary.lesson(id), lesson.kind == .song || id.hasPrefix(MyPieces.idPrefix) else { continue }
            var p = pieces[id] ?? Piece(title: lesson.title, times: 0, bestStars: 0, speed: nil)
            p.times += 1
            p.bestStars = max(p.bestStars, r.stars)
            if r.mode == "play" || r.mode == "recital", r.stars >= 2, let t = r.tempoPercent { p.speed = max(p.speed ?? 0, t) }
            pieces[id] = p
        }
        let board = FixIt.board(records, now: now, calendar: calendar)
        let recitals = week.filter { $0.mode == "recital" }.map { r in
            "\(LessonLibrary.lesson(r.lessonID)?.title ?? r.lessonID): \(Int((r.accuracy * 100).rounded()))% (\(r.stars)★)"
        }
        let theory = week.filter { $0.mode == "theory" }.map { r -> String in
            let parts = r.lessonID.split(separator: ":")
            let level = parts.count > 1 ? ExamLevel(rawValue: String(parts[1]))?.name ?? "" : ""
            let page = parts.count > 2 ? " page \(parts[2])" : ""
            return "\(level)\(page): \(Int((r.accuracy * 8).rounded()))/8"
        }
        let dynamics = week.filter { $0.mode == "dynamics" }.compactMap { r -> String? in
            guard let c = Dynamics.challenge(r.lessonID) else { return nil }
            return "\(c.title): \(r.stars)★"
        }
        let learned = week.filter { $0.mode == nil || $0.mode == "teach" }.compactMap { r -> String? in
            guard r.stars > 0, let l = LessonLibrary.lesson(r.lessonID), l.kind == .learn else { return nil }
            return l.title
        }
        var report = TeacherReport(
            name: name, from: from, to: now, level: Studio.currentLevel(records), minutes: minutes,
            pieces: pieces.values.sorted { ($0.times, $0.title) > ($1.times, $1.title) },
            troubleSpots: board.open.prefix(5).map { "\($0.title) (missed \($0.slips)×)" },
            fixedSpots: board.squashed.filter { ($0.squashedAt ?? .distantPast) >= from }.prefix(5).map(\.title),
            mockRecitals: recitals, theory: Array(theory.prefix(6)), dynamics: dynamics,
            newSkills: Array(NSOrderedSet(array: learned).array as? [String] ?? []))
        report.patterns = SkillCoach.focus(skills, now: now, limit: 3).map {
            "\($0.skill.title): \($0.recentSlips) slips in the last 3 weeks"
        }
        report.strengths = SkillCoach.strengths(skills, now: now).prefix(3).map(\.skill.title)
        return report
    }

    /// The report as plain text (for email or Messages).
    public var text: String {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        var lines = ["Piano practice report: \(name)", "\(f.string(from: from)) to \(f.string(from: to)) · working at \(level.name)", ""]
        lines.append("Practice: \(totalMinutes) minutes on \(daysPractised) of 7 days (\(minutes.map(String.init).joined(separator: ", ")))")
        if !newSkills.isEmpty { lines.append("New ideas learned: \(newSkills.joined(separator: ", "))") }
        if !pieces.isEmpty {
            lines.append("")
            lines.append("Pieces:")
            for p in pieces.prefix(8) {
                lines.append("• \(p.title): played \(p.times)×, best \(p.bestStars)★\(p.speed.map { ", steady at \($0)% speed" } ?? "")")
            }
        }
        if !patterns.isEmpty { lines += ["", "Patterns I've noticed:"] + patterns.map { "• \($0)" } }
        if !strengths.isEmpty { lines.append("Going well: \(strengths.joined(separator: ", "))") }
        if !troubleSpots.isEmpty { lines += ["", "Tricky spots to look at:"] + troubleSpots.map { "• \($0)" } }
        if !fixedSpots.isEmpty { lines += ["", "Tricky spots fixed this week:"] + fixedSpots.map { "• \($0)" } }
        if !mockRecitals.isEmpty { lines += ["", "Mock recitals:"] + mockRecitals.map { "• \($0)" } }
        if !theory.isEmpty { lines += ["", "Theory workbook:"] + theory.map { "• \($0)" } }
        if !dynamics.isEmpty { lines += ["", "Loud and soft:"] + dynamics.map { "• \($0)" } }
        lines += ["", "From Piano Teacher, the practice app we use at home."]
        return lines.joined(separator: "\n")
    }
}
