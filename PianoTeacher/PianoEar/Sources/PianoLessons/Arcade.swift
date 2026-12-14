import Foundation

// The Arcade: short, replayable games that use the real piano as the
// controller. Pure rules here; the screens live in the app.
//
// - Note Rush: 60 seconds, read the note on the staff and play it. A streak
//   raises the score multiplier. Trains fast note reading.
// - Pip Says: Pip plays a tune that grows by one note each round; play it
//   back. Trains memory and ear.
//
// Wrong notes never take points away. They only break a streak (Rush) or
// use up the one second chance (Pip Says).

public enum ArcadeGame: String, CaseIterable, Sendable, Identifiable {
    case noteRush = "arcade-rush"
    case pipSays = "arcade-pip-says"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .noteRush: "Note Rush"
        case .pipSays: "{buddy} Says"
        }
    }

    public var pitch: String {
        switch self {
        case .noteRush: "60 seconds. Read it, play it, chain a streak."
        case .pipSays: "{buddy} plays a tune. Play it back. It grows every round."
        }
    }

    public var symbol: String {
        switch self {
        case .noteRush: "bolt.fill"
        case .pipSays: "brain.head.profile"
        }
    }

    /// What the score counts.
    public var unit: String {
        switch self {
        case .noteRush: "points"
        case .pipSays: "notes"
        }
    }

    /// Bronze, silver and gold.
    public var medalScores: [Int] {
        switch self {
        case .noteRush: [100, 300, 600]
        case .pipSays: [4, 7, 10]
        }
    }

    /// 0 none, 1 bronze, 2 silver, 3 gold.
    public func medal(for score: Int) -> Int {
        medalScores.filter { score >= $0 }.count
    }

    /// The next medal to aim for, if any.
    public func nextMedal(after score: Int) -> Int? {
        medalScores.first { $0 > score }
    }

    /// XP for one game. Rewards effort a little and skill more, with a cap
    /// so the Arcade tops up lessons rather than replacing them.
    public func xp(for score: Int) -> Int {
        switch self {
        case .noteRush: min(40, 5 + score / 25)
        case .pipSays: min(40, 5 + 3 * score)
        }
    }

    public static func game(forLesson id: String) -> ArcadeGame? { ArcadeGame(rawValue: id) }
}

public enum MedalName {
    public static func name(_ medal: Int) -> String {
        switch medal {
        case 3: "Gold"
        case 2: "Silver"
        case 1: "Bronze"
        default: "No medal yet"
        }
    }
}

// MARK: - Which notes

/// The notes a player has met so far, so games only use what they know.
public enum ArcadeNotes {
    public struct Pool: Sendable, Equatable {
        public var notes: [Int]
        /// A short name for the current range, shown in the game.
        public var name: String
        /// Whether notes go on the bass staff.
        public var usesBass: Bool
    }

    /// Concepts are "learned" once their learn lesson has any stars.
    public static func learnedConcepts(finishedLessons: Set<String>) -> Set<String> {
        var out: Set<String> = []
        for lesson in LessonLibrary.all where lesson.lessonKind == .learn && finishedLessons.contains(lesson.id) {
            if let c = lesson.concept { out.insert(c) }
        }
        return out
    }

    public static func pool(finishedLessons: Set<String>) -> Pool {
        let learned = learnedConcepts(finishedLessons: finishedLessons)
        var notes = [60, 62, 64, 65, 67]                       // C4 to G4: day one
        var name = "Middle C position"
        if learned.contains("treble-staff") {
            notes += [69, 71, 72, 74, 76]                       // up to E5
            name = "Treble staff"
        }
        var bass = false
        if learned.contains("bass-clef") {
            notes += [48, 50, 52, 53, 55, 57, 59]               // C3 to B3
            name = "Both staves"
            bass = true
        }
        if learned.contains("sharps-flats") {
            notes += [61, 63, 66, 68, 70]                       // the black keys by middle C
            name += " + sharps & flats"
        }
        return Pool(notes: notes.sorted(), name: name, usesBass: bass)
    }

    /// Pip Says keeps to a hand-sized window: five neighbouring white keys
    /// to start, C to B once the treble staff is learned. (Never both ends of
    /// an octave: the ear can mistake the top one for the bottom one ringing.)
    public static func pipSaysKeys(finishedLessons: Set<String>) -> [Int] {
        let learned = learnedConcepts(finishedLessons: finishedLessons)
        if learned.contains("treble-staff") { return [60, 62, 64, 65, 67, 69, 71] }
        return [60, 62, 64, 65, 67]
    }
}

// MARK: - Note Rush

public struct NoteRush: Sendable {
    public static let seconds: Double = 60
    public static let pointsPerNote = 10

    public let pool: [Int]
    public private(set) var target: Int
    public private(set) var score = 0
    public private(set) var hits = 0
    public private(set) var misses = 0
    public private(set) var streak = 0
    public private(set) var bestStreak = 0
    private var rng: LessonRandom

    public init(pool: [Int], seed: UInt64) {
        precondition(!pool.isEmpty)
        self.pool = pool
        var rng = LessonRandom(seed: seed)
        self.target = pool.randomElement(using: &rng) ?? 60
        self.rng = rng
    }

    /// ×1, then ×2 after 5 in a row, ×3 after 10, ×4 after 15.
    public var multiplier: Int { 1 + min(3, streak / 5) }

    /// Notes in a row needed for the next multiplier step, if any.
    public var toNextMultiplier: Int? { multiplier >= 4 ? nil : 5 - streak % 5 }

    /// The right note was played: score it and move on. Returns the points.
    @discardableResult
    public mutating func hit() -> Int {
        let points = Self.pointsPerNote * multiplier
        score += points
        hits += 1
        streak += 1
        bestStreak = max(bestStreak, streak)
        advance()
        return points
    }

    /// A clearly wrong note: the streak resets. No points are lost.
    public mutating func miss() {
        misses += 1
        streak = 0
    }

    /// Share of attempts that were right.
    public var accuracy: Double {
        hits + misses == 0 ? 0 : Double(hits) / Double(hits + misses)
    }

    private mutating func advance() {
        // Never the same note twice in a row, and no octave jumps onto a
        // note's own overtone (an octave or 12th above the last one), which
        // the ear can confuse with the last note still ringing.
        let last = target
        let options = pool.filter { n in n != last && n - last != 12 && n - last != 19 }
        target = (options.isEmpty ? pool : options).randomElement(using: &rng) ?? last
    }
}

// MARK: - Pip Says

public struct PipSays: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// Right note, more to go in this round.
        case correct
        /// Whole tune played back: a new, longer round starts.
        case roundComplete
        /// Wrong note, but the second chance kicks in: Pip plays it again.
        case secondChance
        case gameOver
    }

    public let keys: [Int]
    public private(set) var sequence: [Int] = []
    /// How far into the sequence the player is this round.
    public private(set) var position = 0
    public private(set) var secondChanceUsed = false
    public private(set) var isOver = false
    private var rng: LessonRandom

    public init(keys: [Int], seed: UInt64) {
        precondition(keys.count >= 2)
        self.keys = keys
        self.rng = LessonRandom(seed: seed)
        sequence = [nextNote()]
        sequence.append(nextNote())        // start at two notes: one is too easy
    }

    /// Longest tune played back in full.
    public var score: Int { max(0, sequence.count - 1) }
    public var expected: Int? { isOver ? nil : sequence[position] }
    public var round: Int { sequence.count - 1 }

    public mutating func play(_ note: Int) -> Outcome {
        guard !isOver else { return .gameOver }
        guard note == sequence[position] else {
            if secondChanceUsed {
                isOver = true
                return .gameOver
            }
            secondChanceUsed = true
            position = 0
            return .secondChance
        }
        position += 1
        if position == sequence.count {
            sequence.append(nextNote())
            position = 0
            return .roundComplete
        }
        return .correct
    }

    /// Stop now (for example, the kid tapped "Done").
    public mutating func end() { isOver = true }

    private mutating func nextNote() -> Int {
        // Avoid three of the same note in a row: it's dull and hard to count.
        let tail = sequence.suffix(2)
        let options = keys.filter { k in !(tail.count == 2 && tail.allSatisfy { $0 == k }) }
        return options.randomElement(using: &rng) ?? keys[0]
    }
}

// MARK: - Records

public enum ArcadeRecords {
    /// A player's best score in a game, from their plays.
    public static func best(_ game: ArcadeGame, in records: [PlayRecord]) -> Int {
        records.filter { $0.lessonID == game.rawValue }.map(\.score).max() ?? 0
    }

    /// The best score anyone else has, for a "beat this" target.
    public static func rival(_ game: ArcadeGame, others: [UUID: [PlayRecord]]) -> (id: UUID, score: Int)? {
        others.compactMap { id, recs -> (UUID, Int)? in
            let b = best(game, in: recs)
            return b > 0 ? (id, b) : nil
        }
        .max { $0.1 < $1.1 }
        .map { (id: $0.0, score: $0.1) }
    }
}
