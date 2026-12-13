import Foundation
import PianoEar

// The listening teacher: turns each lesson into a short run of bite-sized
// challenges, Duolingo style. The teacher demonstrates (plays the phrase
// through the speaker while the keys light up), then listens while the kid
// plays it back on the real piano. Mistakes never end a lesson: they only
// cost a little XP.
//
// Pure logic, no audio or UI, so it is tested with `swift test`.

// MARK: - Course

/// A unit on the path: a handful of lessons with a theme.
public struct CourseUnit: Sendable, Identifiable, Equatable {
    public var id: Int
    public var title: String
    public var subtitle: String
    /// Colour name the app maps to a palette colour.
    public var colorName: String
    public var lessonIDs: [String]
}

public enum Course {
    /// The path: every bundled lesson in order, five per unit.
    public static let units: [CourseUnit] = makeUnits(LessonLibrary.all)

    static let unitThemes: [(String, String, String)] = [
        ("First Notes", "Middle C and the right hand", "blue"),
        ("Songs and Thirds", "First tunes, first two-note sounds", "purple"),
        ("Two Hands", "Chords and taking turns", "teal"),
        ("Famous Tunes", "Songs everyone knows", "orange"),
        ("New Places", "Moving around the keyboard", "pink"),
        ("Big Finish", "Chords, Jingle Bells and Bach", "green"),
    ]

    public static func makeUnits(_ lessons: [Lesson], perUnit: Int = 5) -> [CourseUnit] {
        let sorted = lessons.sorted { $0.order < $1.order }
        var units: [CourseUnit] = []
        var index = 0
        while index < sorted.count {
            let chunk = sorted[index..<min(index + perUnit, sorted.count)]
            let n = units.count
            let theme = n < unitThemes.count ? unitThemes[n] : ("Unit \(n + 1)", "More music", "blue")
            units.append(CourseUnit(id: n + 1, title: theme.0, subtitle: theme.1,
                                    colorName: theme.2, lessonIDs: chunk.map(\.id)))
            index += perUnit
        }
        return units
    }

    public static func unit(containing lessonID: String) -> CourseUnit? {
        units.first { $0.lessonIDs.contains(lessonID) }
    }
}

// MARK: - Challenges

/// One bite-sized task inside a lesson.
public struct Challenge: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        /// A note (or chord) is shown on the staff: play it.
        case findNote
        /// The teacher plays a short phrase; play it back.
        case listenAndCopy
        /// The teacher plays one of a few lit keys without saying which;
        /// play the one you heard.
        case whichNote
        /// A note is shown on the staff: tap its name. No piano needed.
        case nameNote
        /// Play the whole piece from the music, no demo first.
        case readAndPlay
    }

    public var id: Int
    public var kind: Kind
    /// What to play, as a small lesson (beats start at 0). For `nameNote`
    /// it holds the single note shown on the staff.
    public var phrase: Lesson
    /// `whichNote`: the keys that light up as candidates.
    /// `nameNote`: the MIDI notes whose names are offered as buttons.
    public var choices: [Int]
    /// `whichNote` / `nameNote`: the right answer.
    public var answer: Int?
    /// What the teacher says to introduce it.
    public var prompt: String

    /// The teacher plays it through the speaker before listening.
    public var demonstratesFirst: Bool { kind == .listenAndCopy || kind == .whichNote }
    /// The kid answers on the piano (everything except `nameNote`).
    public var listens: Bool { kind != .nameNote }
}

/// A note to play through the speaker during a demonstration.
public struct DemoNote: Sendable, Equatable {
    public var midi: Int
    /// Seconds from the start of the demo.
    public var start: Double
    public var duration: Double
    /// Index into the phrase's steps, so the app can light the right keys.
    public var step: Int

    public init(midi: Int, start: Double, duration: Double, step: Int) {
        self.midi = midi; self.start = start; self.duration = duration; self.step = step
    }
}

public enum Teacher {

    /// The challenges for one lesson, in order. Deterministic: the same
    /// lesson always gives the same run (so it can be tested and tuned).
    public static func challenges(for lesson: Lesson) -> [Challenge] {
        var rng = LessonRandom(seed: UInt64(lesson.order) &* 2_654_435_761 &+ 17)
        var out: [Challenge] = []
        func add(_ kind: Challenge.Kind, _ phrase: Lesson, choices: [Int] = [], answer: Int? = nil, prompt: String) {
            out.append(Challenge(id: out.count, kind: kind, phrase: phrase, choices: choices,
                                 answer: answer, prompt: prompt))
        }

        let steps = WaitModeSession.steps(for: lesson)
        guard let first = steps.first else { return [] }
        let phrases = Self.phrases(of: lesson)
        let singles = singleNotes(in: lesson)

        // 1. Warm up: find the first note (or chord).
        add(.findNote, single(lesson, notes: Array(first.notes).sorted(), hand: handOf(first, in: lesson)),
            prompt: first.notes.count > 1 ? "Warm-up! Find this chord and play it." : "Warm-up! Find this note and play it.")

        // 2. Copy the first phrase.
        if let p = phrases.first {
            add(.listenAndCopy, p, prompt: "Listen to me first, then copy me.")
        }

        // 3. Name a note from the piece (a quick tap, no piano).
        if let target = singles.randomElement(using: &rng) {
            let choices = nameChoices(for: target, rng: &rng)
            add(.nameNote, single(lesson, notes: [target], hand: target < 60 ? .left : .right),
                choices: choices, answer: target, prompt: "Quick one: what's this note called?")
        }

        // 4. Copy the next phrase.
        if phrases.count > 1 {
            add(.listenAndCopy, phrases[1], prompt: "Here comes the next bit. Listen, then play.")
        }

        // 5. Ear training: which of these keys did I play?
        if let (choices, answer) = earChoices(from: singles, unit: (lesson.order - 1) / 5, rng: &rng) {
            add(.whichNote, single(lesson, notes: [answer], hand: answer < 60 ? .left : .right),
                choices: choices, answer: answer,
                prompt: "Ears on! I'll play one of the glowing keys. Which one was it?")
        }

        // 6. One more phrase for longer pieces.
        if phrases.count > 2 {
            add(.listenAndCopy, phrases[2], prompt: "You're getting it. Copy this one.")
        }

        // 7. The whole thing, from the music.
        add(.readAndPlay, lesson, prompt: phrases.count > 1
            ? "Now the whole piece, reading the music. I'll be listening."
            : "Now play it from the music. I'll be listening.")
        return out
    }

    /// Splits a lesson into phrases of about two bars, each at least three
    /// notes long (shorter ones join the next).
    public static func phrases(of lesson: Lesson, barsPerPhrase: Int = 2) -> [Lesson] {
        let bpb = lesson.beatsPerBar
        let bars = max(1, lesson.barCount)
        var out: [Lesson] = []
        var startBar = 0
        while startBar < bars {
            var endBar = min(bars, startBar + barsPerPhrase)
            var piece = slice(lesson, from: Double(startBar) * bpb, to: Double(endBar) * bpb)
            while WaitModeSession.steps(for: piece).count < 3 && endBar < bars {
                endBar += 1
                piece = slice(lesson, from: Double(startBar) * bpb, to: Double(endBar) * bpb)
            }
            if !WaitModeSession.steps(for: piece).isEmpty { out.append(piece) }
            startBar = endBar
        }
        // A short last phrase joins the one before it.
        if out.count > 1, let last = out.last, WaitModeSession.steps(for: last).count < 3 {
            out.removeLast()
            let prev = out.removeLast()
            out.append(slice(lesson, from: beatOffset(of: prev), to: lesson.lengthInBeats + 1))
        }
        return out
    }

    /// The events of `lesson` between two beats (whole bars), moved to start at 0.
    static func slice(_ lesson: Lesson, from start: Double, to end: Double) -> Lesson {
        var piece = lesson
        piece.events = lesson.events
            .filter { $0.beat >= start - 1e-9 && $0.beat < end - 1e-9 }
            .map { var e = $0; e.beat -= start; return e }
        piece.id = "\(lesson.id)@\(start)"
        piece.summary = String(start)   // remembers where it came from
        return piece
    }

    static func beatOffset(of piece: Lesson) -> Double { Double(piece.summary) ?? 0 }

    /// A one-bar lesson holding a single note or chord.
    static func single(_ lesson: Lesson, notes: [Int], hand: Hand) -> Lesson {
        var piece = lesson
        piece.id = "\(lesson.id)#\(notes.map(String.init).joined(separator: "-"))"
        let bar = lesson.beatsPerBar
        let duration: Double = Lesson.drawableDurations.contains(bar) ? bar : 2
        var events = [LessonEvent(beat: 0, duration: duration, notes: notes, hand: hand)]
        if duration < bar { events.append(LessonEvent(beat: duration, duration: bar - duration, notes: [], hand: hand)) }
        piece.events = events
        return piece
    }

    static func handOf(_ step: LessonStep, in lesson: Lesson) -> Hand {
        step.eventIndexes.first.map { lesson.events[$0].hand } ?? .right
    }

    /// Distinct notes played on their own in the lesson, most used first.
    static func singleNotes(in lesson: Lesson) -> [Int] {
        var counts: [Int: Int] = [:]
        for e in lesson.events where e.notes.count == 1 { counts[e.notes[0], default: 0] += 1 }
        if counts.isEmpty { for e in lesson.events { for n in e.notes { counts[n, default: 0] += 1 } } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// "C", "F#", "Bb": the name without the octave.
    public static func letter(_ midi: Int, preferFlats: Bool = false) -> String {
        String(Piano.name(midi, preferFlats: preferFlats).prefix { !$0.isNumber && $0 != "-" })
    }

    /// Three different note names (letters), one of them right.
    static func nameChoices(for target: Int, rng: inout LessonRandom) -> [Int] {
        // Neighbouring white keys make good wrong answers.
        let whites = (target - 7...target + 7).filter { !Piano.isBlack($0) && $0 != target }
        var wrong = whites.filter { Teacher.letter($0) != Teacher.letter(target) }
        wrong.shuffle(using: &rng)
        var picked: [Int] = []
        for n in wrong where !picked.contains(where: { Teacher.letter($0) == Teacher.letter(n) }) {
            picked.append(n)
            if picked.count == 2 { break }
        }
        var choices = picked + [target]
        choices.shuffle(using: &rng)
        return choices
    }

    /// Two candidates in the first unit, three later; at least two
    /// semitones apart so they are easy to tell apart by ear.
    static func earChoices(from singles: [Int], unit: Int, rng: inout LessonRandom) -> ([Int], Int)? {
        let want = unit == 0 ? 2 : 3
        var pool: [Int] = []
        // Never an octave or octave-plus-fifth apart: those share harmonics,
        // so the ear could not tell a wrong answer from a right one.
        func distinct(_ a: Int, _ b: Int) -> Bool { abs(a - b) >= 2 && ![12, 19, 24].contains(abs(a - b)) }
        for n in singles where pool.allSatisfy({ distinct($0, n) }) { pool.append(n) }
        // Too few notes in the piece (lesson 1 is all Cs): borrow friendly ones.
        let base = singles.first ?? 60
        for extra in [base + 4, base + 7, base - 3, base + 2] where pool.count < want {
            if pool.allSatisfy({ distinct($0, extra) }) { pool.append(extra) }
        }
        guard pool.count >= 2 else { return nil }
        var choices = Array(pool.prefix(want))
        choices.sort()
        guard let answer = choices.randomElement(using: &rng) else { return nil }
        return (choices, answer)
    }

    /// The demonstration: each step of the phrase at a gentle tempo.
    /// `tempoScale` below 1 slows it down.
    public static func demo(of phrase: Lesson, tempoScale: Double = 0.85) -> [DemoNote] {
        let bpm = max(40, min(phrase.tempo, 100)) * tempoScale
        let secondsPerBeat = 60 / bpm
        let steps = WaitModeSession.steps(for: phrase)
        var out: [DemoNote] = []
        for (i, step) in steps.enumerated() {
            for index in step.eventIndexes {
                let e = phrase.events[index]
                for n in e.notes {
                    out.append(DemoNote(midi: n, start: step.beat * secondsPerBeat,
                                        duration: max(0.25, e.duration * secondsPerBeat * 0.92), step: i))
                }
            }
        }
        return out
    }
}

// MARK: - XP and stars

public enum XP {
    /// Points for one challenge. Mistakes and help cost a little; never below 2.
    public static func forChallenge(mistakes: Int, usedHelp: Bool) -> Int {
        if usedHelp { return 3 }
        return max(4, 10 - 2 * mistakes)
    }
    /// Extra points for doing challenges first time in a row: +2 from the
    /// third in a row, +4 from the fifth.
    public static func comboBonus(_ combo: Int) -> Int {
        combo >= 5 ? 4 : (combo >= 3 ? 2 : 0)
    }
    /// Finishing a lesson.
    public static let lessonBonus = 10
    /// No mistakes at all.
    public static let perfectBonus = 5
    /// The default daily goal.
    public static let dailyGoal = 50

    /// Total for a lesson, bonuses included.
    public static func total(perChallenge: [Int], mistakes: Int, usedHelp: Bool) -> Int {
        perChallenge.reduce(0, +) + lessonBonus + (mistakes == 0 && !usedHelp ? perfectBonus : 0)
    }

    /// 1 to 3 stars from the share of challenges done first time.
    public static func stars(cleanChallenges: Int, of count: Int) -> Int {
        guard count > 0 else { return 3 }
        let share = Double(cleanChallenges) / Double(count)
        if share >= 0.85 { return 3 }
        if share >= 0.6 { return 2 }
        return 1
    }
}

// MARK: - A lesson run

/// Keeps score while the kid works through a lesson's challenges.
public struct TeacherRun: Sendable {
    public let lesson: Lesson
    public let challenges: [Challenge]
    public private(set) var index = 0
    public private(set) var xpEarned: [Int] = []
    public private(set) var mistakes = 0
    public private(set) var usedHelp = false
    public private(set) var cleanChallenges = 0

    private var currentMistakes = 0
    private var currentHelp = false

    public init(lesson: Lesson) {
        self.lesson = lesson
        self.challenges = Teacher.challenges(for: lesson)
    }

    public var current: Challenge? { index < challenges.count ? challenges[index] : nil }
    public var isFinished: Bool { index >= challenges.count }
    /// 0...1 for the progress bar.
    public var progress: Double { challenges.isEmpty ? 1 : Double(index) / Double(challenges.count) }

    public mutating func noteMistake() { currentMistakes += 1; mistakes += 1 }
    public mutating func noteHelp() { currentHelp = true; usedHelp = true }

    /// Challenges done first time in a row, right now.
    public private(set) var combo = 0
    /// Longest run of first-time challenges in this lesson.
    public private(set) var bestCombo = 0

    /// The current challenge is done. Returns the XP it earned (combo
    /// bonus included).
    @discardableResult
    public mutating func complete() -> Int {
        guard !isFinished else { return 0 }
        var xp = XP.forChallenge(mistakes: currentMistakes, usedHelp: currentHelp)
        if currentMistakes == 0 && !currentHelp {
            cleanChallenges += 1
            combo += 1
            bestCombo = max(bestCombo, combo)
            xp += XP.comboBonus(combo)
        } else {
            combo = 0
        }
        xpEarned.append(xp)
        currentMistakes = 0
        currentHelp = false
        index += 1
        return xp
    }

    public var totalXP: Int { XP.total(perChallenge: xpEarned, mistakes: mistakes, usedHelp: usedHelp) }
    public var stars: Int { XP.stars(cleanChallenges: cleanChallenges, of: challenges.count) }
    public var accuracy: Double { challenges.isEmpty ? 1 : Double(cleanChallenges) / Double(challenges.count) }
}

// MARK: - What the teacher says

public enum TeacherLines {
    public static let praise = [
        "Nailed it!", "Yes! That's it.", "Beautiful.", "Perfect!", "You've got good ears.",
        "Spot on!", "Lovely playing.", "Exactly right.", "Ooh, nice.", "That sounded great!",
    ]
    public static let afterMistake = [
        "Got there! Nice work.", "There it is!", "You figured it out.", "That's the one!",
    ]
    public static let tryAgain = [
        "Not quite. Have another go.", "Close! Try again.", "Hmm, listen once more?",
        "Almost. You can do it.", "Try that again, nice and slow.",
    ]
    public static let tips = [
        "Tip: curve your fingers like you're holding a ball.",
        "Tip: keep your wrist loose and level.",
        "Tip: say the note names out loud as you play.",
        "Tip: slow is smooth, smooth is fast.",
        "Tip: your thumb is finger 1, your pinky is 5.",
    ]

    /// A line picked by a counter, so it changes but tests stay stable.
    public static func pick(_ lines: [String], _ n: Int) -> String {
        lines.isEmpty ? "" : lines[((n % lines.count) + lines.count) % lines.count]
    }

    public static func heard(_ notes: Set<Int>) -> String {
        let names = notes.sorted().map { Piano.name($0) }.joined(separator: " and ")
        return names.isEmpty ? "" : "I heard \(names)."
    }
}

/// SplitMix64 for choosing challenges (PianoSynth's generator is not
/// available to the app).
public struct LessonRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
