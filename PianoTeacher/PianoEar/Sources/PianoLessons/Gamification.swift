import Foundation

// The game layer: levels, daily quests, achievements and the weekly
// Family Cup. Pure logic over a list of plays, so it can be tested without
// the app. The app turns its stored results into `PlayRecord`s.

/// One thing a kid did, as the game layer sees it.
public struct PlayRecord: Sendable, Equatable {
    public var lessonID: String
    public var date: Date
    public var stars: Int
    public var accuracy: Double
    public var xp: Int
    /// nil (Learn), "play", "teach", "chest" or "quest".
    public var mode: String?
    public var bestCombo: Int
    /// Ear-training answers right first time in this lesson.
    public var earFirstTry: Int
    /// Rhythm echoes graded "great".
    public var greatRhythms: Int
    /// Duets finished.
    public var duets: Int
    /// Tricky-bit drills finished.
    public var spotDrills: Int
    public var seconds: Double
    /// Arcade score (points or notes); 0 for lessons.
    public var score: Int
    /// Play mode: the speed it was played at (50, 75 or 100).
    public var tempoPercent: Int?
    /// Bars where notes were missed (for Fix-it Missions).
    public var slips: [FixIt.Spot] = []

    public init(lessonID: String, date: Date, stars: Int = 0, accuracy: Double = 0, xp: Int = 0,
                mode: String? = nil, bestCombo: Int = 0, earFirstTry: Int = 0, greatRhythms: Int = 0,
                duets: Int = 0, spotDrills: Int = 0, seconds: Double = 0, score: Int = 0, tempoPercent: Int? = nil,
                slips: [FixIt.Spot] = []) {
        self.tempoPercent = tempoPercent
        self.slips = slips
        self.lessonID = lessonID; self.date = date; self.stars = stars; self.accuracy = accuracy
        self.xp = xp; self.mode = mode; self.bestCombo = bestCombo; self.earFirstTry = earFirstTry
        self.greatRhythms = greatRhythms; self.duets = duets; self.spotDrills = spotDrills; self.seconds = seconds
        self.score = score
    }

    /// A real lesson played (not a chest or quest reward, not the Arcade).
    /// An allow-list on purpose: breathing, theory pages, mock exams and the
    /// rest must not tick "finish a lesson" quests or lesson badges.
    public var isLesson: Bool { mode == nil || Self.lessonModes.contains(mode!) }
    static let lessonModes: Set<String> = ["teach", "play", "recital", "duet"]
    /// Other ways of playing the piano that count as practice for daily goals.
    static let practiceModes: Set<String> = ["fixit", "detective", "dynamics", "compose", "exam", "take"]
    /// An Arcade game.
    public var isArcade: Bool { mode == "arcade" }
    /// A song from the Song Book.
    public var isSongBook: Bool { mode == "songbook" }
    /// Time at the piano: lessons, Arcade games and Song Book songs.
    public var isPlaying: Bool { isLesson || isArcade || isSongBook || mode.map(Self.practiceModes.contains) == true }
}

// MARK: - Levels

/// Player level from total XP. Each level needs a bit more than the last,
/// so early levels come quickly (hooks) and later ones feel earned.
public struct PlayerLevel: Sendable, Equatable {
    public var level: Int
    /// XP into this level, and how much the level needs.
    public var into: Int
    public var needed: Int
    public var title: String
    public var progress: Double { needed == 0 ? 1 : Double(into) / Double(needed) }

    /// XP needed to go from `level` to `level + 1`.
    public static func cost(of level: Int) -> Int { 60 + (level - 1) * 30 }

    public static func titleFor(_ level: Int) -> String {
        let titles = ["Key Finder", "Note Spotter", "Melody Maker", "Rhythm Rider", "Chord Builder",
                      "Duet Partner", "Stage Star", "Concert Hero", "Piano Legend", "Maestro"]
        return titles[min(titles.count - 1, (level - 1) / 3)]
    }

    public init(xp: Int) {
        var level = 1
        var left = max(0, xp)
        while left >= Self.cost(of: level) {
            left -= Self.cost(of: level)
            level += 1
        }
        self.level = level
        self.into = left
        self.needed = Self.cost(of: level)
        self.title = Self.titleFor(level)
    }

    /// Levels crossed when going from `before` to `after` XP.
    public static func levelsGained(from before: Int, to after: Int) -> [Int] {
        let a = PlayerLevel(xp: before).level, b = PlayerLevel(xp: after).level
        return b > a ? Array((a + 1)...b) : []
    }
}

// MARK: - Daily quests

/// A small goal for today. Three are picked each day, the same for both
/// kids (so they can compare), different each day.
public struct Quest: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case lessons, xp, combo, threeStars, earTraining, rhythm, duet, minutes, newLesson, spotDrill
        case arcade, rushScore, pipSaysScore, songBook
    }
    public var kind: Kind
    public var target: Int
    public var reward: Int
    public var id: String { "\(kind.rawValue)-\(target)" }

    public var title: String {
        switch kind {
        case .lessons: target == 1 ? "Finish a lesson" : "Finish \(target) lessons"
        case .xp: "Earn \(target) XP"
        case .combo: "Get a \(target)× combo"
        case .threeStars: target == 1 ? "Get 3 stars on a lesson" : "Get 3 stars on \(target) lessons"
        case .earTraining: "Ace \(target) ear-training notes first try"
        case .rhythm: target == 1 ? "Nail a rhythm echo" : "Nail \(target) rhythm echoes"
        case .duet: "Play a duet with {buddy}"
        case .minutes: "Practise for \(target) minutes"
        case .newLesson: "Unlock a new lesson"
        case .spotDrill: "Beat a tricky bit"
        case .arcade: "Play an Arcade game"
        case .rushScore: "Score \(target) in Note Rush"
        case .pipSaysScore: "Remember \(target) notes in {buddy} Says"
        case .songBook: "Play a song from your Song Book"
        }
    }

    public var symbol: String {
        switch kind {
        case .lessons: "checkmark.seal.fill"
        case .xp: "bolt.fill"
        case .combo: "flame.fill"
        case .threeStars: "star.fill"
        case .earTraining: "ear.fill"
        case .rhythm: "metronome.fill"
        case .duet: "music.quarternote.3"
        case .minutes: "timer"
        case .newLesson: "lock.open.fill"
        case .spotDrill: "scope"
        case .arcade: "gamecontroller.fill"
        case .rushScore: "bolt.fill"
        case .pipSaysScore: "brain.head.profile"
        case .songBook: "book.fill"
        }
    }

    /// How far along today's plays are (capped at `target`).
    public func progress(today: [PlayRecord], everBefore: [PlayRecord]) -> Int {
        let lessons = today.filter(\.isLesson)
        let playing = today.filter(\.isPlaying)
        let games = today.filter(\.isArcade)
        let value: Int
        switch kind {
        case .lessons: value = lessons.count
        case .xp: value = playing.reduce(0) { $0 + $1.xp }
        case .combo: value = lessons.map(\.bestCombo).max() ?? 0
        case .threeStars: value = Set(lessons.filter { $0.stars >= 3 }.map(\.lessonID)).count
        case .earTraining: value = lessons.reduce(0) { $0 + $1.earFirstTry }
        case .rhythm: value = lessons.reduce(0) { $0 + $1.greatRhythms }
        case .duet: value = lessons.reduce(0) { $0 + $1.duets }
        case .minutes: value = Int(playing.reduce(0) { $0 + $1.seconds } / 60)
        case .newLesson:
            let old = Set(everBefore.filter { $0.isLesson && $0.stars > 0 }.map(\.lessonID))
            value = Set(lessons.filter { $0.stars > 0 }.map(\.lessonID)).subtracting(old).count
        case .spotDrill: value = lessons.reduce(0) { $0 + $1.spotDrills }
        case .arcade: value = games.count
        case .rushScore:
            value = games.filter { $0.lessonID == ArcadeGame.noteRush.rawValue }.map(\.score).max() ?? 0
        case .pipSaysScore:
            value = games.filter { $0.lessonID == ArcadeGame.pipSays.rawValue }.map(\.score).max() ?? 0
        case .songBook: value = today.filter(\.isSongBook).count
        }
        return min(value, target)
    }

    public func isDone(today: [PlayRecord], everBefore: [PlayRecord]) -> Bool {
        progress(today: today, everBefore: everBefore) >= target
    }

    /// The id under which a claimed reward is stored.
    public func claimID(on day: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "quest-%04d%02d%02d-", c.year ?? 0, c.month ?? 0, c.day ?? 0) + id
    }
}

public enum DailyQuests {
    /// Bonus for finishing all three in a day.
    public static let allDoneBonus = 30

    static let pool: [Quest] = [
        Quest(kind: .lessons, target: 1, reward: 10),
        Quest(kind: .lessons, target: 2, reward: 20),
        Quest(kind: .xp, target: 40, reward: 15),
        Quest(kind: .xp, target: 80, reward: 25),
        Quest(kind: .combo, target: 3, reward: 15),
        Quest(kind: .combo, target: 5, reward: 25),
        Quest(kind: .threeStars, target: 1, reward: 20),
        Quest(kind: .earTraining, target: 2, reward: 15),
        Quest(kind: .rhythm, target: 1, reward: 15),
        Quest(kind: .duet, target: 1, reward: 15),
        Quest(kind: .minutes, target: 5, reward: 15),
        Quest(kind: .minutes, target: 10, reward: 25),
        Quest(kind: .newLesson, target: 1, reward: 20),
        Quest(kind: .spotDrill, target: 1, reward: 15),
        Quest(kind: .arcade, target: 1, reward: 10),
        Quest(kind: .rushScore, target: 200, reward: 15),
        Quest(kind: .pipSaysScore, target: 5, reward: 15),
        Quest(kind: .songBook, target: 1, reward: 15),
    ]

    /// Today's three quests: an easy one, a skill one and a stretch one,
    /// all different kinds. Same for everyone on a given day.
    public static func quests(on day: Date, calendar: Calendar = .current) -> [Quest] {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        let y: Int = c.year ?? 0, m: Int = c.month ?? 0, d: Int = c.day ?? 0
        let seed: Int = y * 10000 + m * 100 + d
        var rng = LessonRandom(seed: UInt64(seed))
        let easy = pool.filter { [.lessons, .minutes, .arcade].contains($0.kind) && $0.reward <= 15 }
        let skill = pool.filter { [.combo, .earTraining, .rhythm, .duet, .spotDrill, .rushScore, .pipSaysScore, .songBook].contains($0.kind) }
        let stretch = pool.filter { $0.reward >= 20 }
        var out: [Quest] = []
        for bucket in [easy, skill, stretch] {
            let options = bucket.filter { q in !out.contains { $0.kind == q.kind } }
            if let q = options.randomElement(using: &rng) { out.append(q) }
        }
        return out
    }
}

// MARK: - Achievements

/// A badge earned for good habits and milestones. Computed from history,
/// so nothing extra has to be stored.
public struct Achievement: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var symbol: String
    /// 1 bronze, 2 silver, 3 gold.
    public var tier: Int
    let test: @Sendable (AchievementFacts) -> Bool

    public static func == (a: Achievement, b: Achievement) -> Bool { a.id == b.id }
}

/// Everything achievements look at.
public struct AchievementFacts: Sendable {
    public var records: [PlayRecord]
    public var streak: Int
    public var totalXP: Int { records.reduce(0) { $0 + $1.xp } }
    var lessons: [PlayRecord] { records.filter(\.isLesson) }
    var games: [PlayRecord] { records.filter(\.isArcade) }
    /// Course lessons only (not sections, missions, drills or imported pieces).
    var courseLessons: [PlayRecord] { lessons.filter { Self.courseIDs.contains($0.lessonID) } }
    static let courseIDs = Set(LessonLibrary.all.map(\.id))
    var finished: Set<String> { Set(courseLessons.filter { $0.stars > 0 }.map(\.lessonID)) }
    /// Then & Now recordings.
    var takes: [ThenAndNow.TakeInfo] {
        records.filter { $0.mode == "take" }.compactMap { r in
            ThenAndNow.pieceID(fromTake: r.lessonID).map { ThenAndNow.TakeInfo(pieceID: $0, date: r.date) }
        }
    }
    /// Mystery tunes worked out by ear.
    var casesSolved: Int { Set(records.filter { $0.mode == "detective" && $0.stars > 0 }.map(\.lessonID)).count }
    /// Duets finished with a partner.
    var partnerDuets: Int { records.filter { $0.mode == "duet" && $0.stars > 0 }.count }
    /// Different trouble spots squashed in Fix-it missions.
    var bugsSquashed: Int { Set(records.filter { $0.mode == "fixit" && $0.stars >= 3 }.map(\.lessonID)).count }
    var starsByLesson: [String: Int] {
        courseLessons.reduce(into: [:]) { $0[$1.lessonID] = max($0[$1.lessonID] ?? 0, $1.stars) }
    }

    public init(records: [PlayRecord], streak: Int) {
        self.records = records
        self.streak = streak
    }
}

public enum Achievements {
    public static let all: [Achievement] = [
        Achievement(id: "first-lesson", title: "First Notes", detail: "Finish your first lesson",
                    symbol: "music.note", tier: 1) { $0.lessons.contains { $0.stars > 0 } },
        Achievement(id: "perfect", title: "Flawless", detail: "Get 3 stars on a lesson",
                    symbol: "star.circle.fill", tier: 1) { $0.lessons.contains { $0.stars >= 3 } },
        Achievement(id: "combo-5", title: "On Fire", detail: "Get a 5× combo",
                    symbol: "flame.fill", tier: 1) { ($0.lessons.map(\.bestCombo).max() ?? 0) >= 5 },
        Achievement(id: "combo-8", title: "Unstoppable", detail: "Get an 8× combo",
                    symbol: "flame.circle.fill", tier: 3) { ($0.lessons.map(\.bestCombo).max() ?? 0) >= 8 },
        Achievement(id: "ears-10", title: "Golden Ears", detail: "Ace 10 ear-training notes first try",
                    symbol: "ear.fill", tier: 2) { $0.lessons.reduce(0) { $0 + $1.earFirstTry } >= 10 },
        Achievement(id: "rhythm-10", title: "Human Metronome", detail: "Nail 10 rhythm echoes",
                    symbol: "metronome.fill", tier: 2) { $0.lessons.reduce(0) { $0 + $1.greatRhythms } >= 10 },
        Achievement(id: "duet-5", title: "Composer", detail: "Play 5 duets with {buddy}",
                    symbol: "music.quarternote.3", tier: 2) { $0.lessons.reduce(0) { $0 + $1.duets } >= 5 },
        Achievement(id: "spot-5", title: "Problem Solver", detail: "Beat 5 tricky bits",
                    symbol: "scope", tier: 2) { $0.lessons.reduce(0) { $0 + $1.spotDrills } >= 5 },
        Achievement(id: "compose-1", title: "Composer", detail: "Make up a song in Melody Maker",
                    symbol: "music.quarternote.3", tier: 1) { f in f.records.contains { $0.mode == "compose" } },
        Achievement(id: "take-1", title: "Time Capsule", detail: "Record yourself playing a piece",
                    symbol: "waveform.circle.fill", tier: 1) { !$0.takes.isEmpty },
        Achievement(id: "take-story", title: "Look How Far", detail: "Record the same piece two weeks apart",
                    symbol: "clock.arrow.circlepath", tier: 2) {
            ThenAndNow.pairs($0.takes).contains { $0.days >= ThenAndNow.storyDays }
        },
        Achievement(id: "detective-1", title: "Case Closed", detail: "Work out a tune by ear",
                    symbol: "magnifyingglass", tier: 1) { $0.casesSolved >= 1 },
        Achievement(id: "detective-10", title: "Super Sleuth", detail: "Work out 10 different tunes by ear",
                    symbol: "ear.and.waveform", tier: 3) { $0.casesSolved >= 10 },
        Achievement(id: "partners-1", title: "Better Together", detail: "Play a duet with a partner",
                    symbol: "person.2.fill", tier: 1) { $0.partnerDuets >= 1 },
        Achievement(id: "partners-10", title: "Dynamic Duo", detail: "Play 10 duets with a partner",
                    symbol: "music.note.house.fill", tier: 2) { $0.partnerDuets >= 10 },
        Achievement(id: "bug-1", title: "Bug Squasher", detail: "Squash your first bug in a Fix-it mission",
                    symbol: "ladybug.fill", tier: 1) { $0.bugsSquashed >= 1 },
        Achievement(id: "bug-10", title: "Exterminator", detail: "Squash 10 bugs",
                    symbol: "ant.fill", tier: 3) { $0.bugsSquashed >= 10 },
        Achievement(id: "streak-3", title: "Habit Forming", detail: "Practise 3 days in a row",
                    symbol: "calendar", tier: 1) { $0.streak >= 3 },
        Achievement(id: "streak-7", title: "Week Warrior", detail: "Practise 7 days in a row",
                    symbol: "calendar.badge.checkmark", tier: 2) { $0.streak >= 7 },
        Achievement(id: "streak-30", title: "Unbreakable", detail: "Practise 30 days in a row",
                    symbol: "crown.fill", tier: 3) { $0.streak >= 30 },
        Achievement(id: "unit-1", title: "Unit Champion", detail: "Finish every lesson in a unit",
                    symbol: "flag.checkered", tier: 1) { f in
            Course.units.contains { u in u.lessonIDs.allSatisfy { (f.starsByLesson[$0] ?? 0) > 0 } }
        },
        Achievement(id: "unit-gold", title: "Gold Unit", detail: "3 stars on every lesson in a unit",
                    symbol: "medal.fill", tier: 3) { f in
            Course.units.contains { u in u.lessonIDs.allSatisfy { (f.starsByLesson[$0] ?? 0) >= 3 } }
        },
        Achievement(id: "lessons-15", title: "Halfway There", detail: "Finish 15 different lessons",
                    symbol: "point.topleft.down.to.point.bottomright.curvepath.fill", tier: 2) { f in
            f.starsByLesson.values.filter { $0 > 0 }.count >= 15
        },
        Achievement(id: "lessons-30", title: "Graduate", detail: "Finish 30 different lessons",
                    symbol: "graduationcap.fill", tier: 3) { f in
            f.starsByLesson.values.filter { $0 > 0 }.count >= 30
        },
        Achievement(id: "historian", title: "Historian", detail: "Collect 5 composer cards",
                    symbol: "books.vertical.fill", tier: 2) { f in
            MusicHistory.collected(finishedLessons: f.finished).count >= 5
        },
        Achievement(id: "time-traveller", title: "Time Traveller", detail: "Collect a Baroque, a Classical and a Romantic card",
                    symbol: "clock.arrow.circlepath", tier: 2) { f in
            let eras = Set(MusicHistory.collected(finishedLessons: f.finished).map(\.era))
            return eras.isSuperset(of: [.baroque, .classical, .romantic])
        },
        Achievement(id: "museum", title: "Museum Curator", detail: "Collect every composer card",
                    symbol: "building.columns.fill", tier: 3) { f in
            MusicHistory.collected(finishedLessons: f.finished).count == MusicHistory.all.count
        },
        Achievement(id: "arcade-first", title: "Insert Coin", detail: "Play your first Arcade game",
                    symbol: "gamecontroller.fill", tier: 1) { $0.games.count > 0 },
        Achievement(id: "rush-gold", title: "Speed Reader", detail: "Win gold in Note Rush",
                    symbol: "bolt.circle.fill", tier: 3) { f in
            ArcadeGame.noteRush.medal(for: ArcadeRecords.best(.noteRush, in: f.games)) >= 3
        },
        Achievement(id: "pip-says-gold", title: "Elephant Memory", detail: "Win gold in {buddy} Says",
                    symbol: "brain.head.profile", tier: 3) { f in
            ArcadeGame.pipSays.medal(for: ArcadeRecords.best(.pipSays, in: f.games)) >= 3
        },
        Achievement(id: "record-breaker", title: "Record Breaker", detail: "Beat your own Arcade record 3 times",
                    symbol: "chart.line.uptrend.xyaxis", tier: 2) { f in
            var broken = 0
            for game in ArcadeGame.allCases {
                var best = 0
                for r in f.games.filter({ $0.lessonID == game.rawValue }).sorted(by: { $0.date < $1.date }) {
                    if best > 0 && r.score > best { broken += 1 }
                    best = max(best, r.score)
                }
            }
            return broken >= 3
        },
        Achievement(id: "chart-reader", title: "Chart Reader", detail: "Play 3 different songs from your Song Book",
                    symbol: "book.fill", tier: 2) { f in
            Set(f.records.filter(\.isSongBook).map(\.lessonID)).count >= 3
        },
        Achievement(id: "pop-star", title: "Pop Star", detail: "Finish every Pop Studio song",
                    symbol: "music.mic", tier: 3) { f in
            let pop = Course.stages.first { $0.name == "Pop Studio" }?.units.flatMap(\.lessonIDs) ?? []
            let songs = pop.filter { id in LessonLibrary.all.first { $0.id == id }?.lessonKind == .song }
            return !songs.isEmpty && songs.allSatisfy { (f.starsByLesson[$0] ?? 0) > 0 }
        },
        Achievement(id: "xp-1000", title: "Thousand Club", detail: "Earn 1,000 XP",
                    symbol: "bolt.circle.fill", tier: 2) { $0.totalXP >= 1000 },
        Achievement(id: "early-bird", title: "Early Bird", detail: "Practise before 8 a.m.",
                    symbol: "sunrise.fill", tier: 1) { f in
            f.records.filter(\.isPlaying).contains { Calendar.current.component(.hour, from: $0.date) < 8 }
        },
        Achievement(id: "comeback", title: "Comeback Kid", detail: "Replay a lesson and beat your stars",
                    symbol: "arrow.uturn.up.circle.fill", tier: 1) { f in
            var best: [String: Int] = [:]
            for r in f.lessons.sorted(by: { $0.date < $1.date }) {
                if let b = best[r.lessonID], r.stars > b { return true }
                best[r.lessonID] = max(best[r.lessonID] ?? 0, r.stars)
            }
            return false
        },
    ]

    public static func earned(_ facts: AchievementFacts) -> [Achievement] {
        all.filter { $0.test(facts) }
    }

    /// Badges in `after` that were not in `before`.
    public static func newlyEarned(before: AchievementFacts, after: AchievementFacts) -> [Achievement] {
        let had = Set(earned(before).map(\.id))
        return earned(after).filter { !had.contains($0.id) }
    }
}

// MARK: - Family Cup

/// A friendly weekly race between the players: XP since Monday.
public enum FamilyCup {
    public struct Standing: Sendable, Equatable {
        public var playerID: UUID
        public var xp: Int
        public var rank: Int
    }

    public static func weekStart(of day: Date, calendar: Calendar = .current) -> Date {
        var cal = calendar
        cal.firstWeekday = 2 // Monday
        return cal.dateInterval(of: .weekOfYear, for: day)?.start ?? cal.startOfDay(for: day)
    }

    /// Standings this week, highest first. Ties share a rank.
    public static func standings(_ byPlayer: [UUID: [PlayRecord]], now: Date = Date(),
                                 calendar: Calendar = .current) -> [Standing] {
        let start = weekStart(of: now, calendar: calendar)
        var totals: [(UUID, Int)] = []
        for (id, recs) in byPlayer {
            let week = recs.filter { $0.date >= start && $0.date <= now }
            let xp: Int = week.reduce(0) { $0 + $1.xp }
            totals.append((id, xp))
        }
        totals.sort { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.uuidString < b.0.uuidString }
        var out: [Standing] = []
        for (i, t) in totals.enumerated() {
            let rank = i > 0 && totals[i - 1].1 == t.1 ? out[i - 1].rank : i + 1
            out.append(Standing(playerID: t.0, xp: t.1, rank: rank))
        }
        return out
    }
}
