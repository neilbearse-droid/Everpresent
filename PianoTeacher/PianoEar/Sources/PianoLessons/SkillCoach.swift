import Foundation

// The Pattern Coach: learns *why* a kid slips, not just where.
//
// Every step a kid plays becomes a `SkillAttempt`. Each attempt exercises some
// skills (reading a bass-clef note, keeping the F♯ of G major, jumping a
// fourth, playing a chord…). When a step goes wrong, the wrong notes say which
// skill was at fault: F instead of F♯ in G major is the key signature, the
// note next door is hand position, the right note an octave out is reading.
//
// A small per-kid model (Bayesian knowledge tracing, with forgetting) keeps a
// mastery estimate for each skill from that evidence. The weakest skills with
// enough evidence become the coach's focus, and the coach writes a fresh
// practice piece aimed at each one. Everything stays on the iPad.

/// A skill the coach tracks.
public enum Skill: String, CaseIterable, Codable, Sendable, Identifiable {
    case keySignature, accidentals, handPosition, leaps, noteReading, ledgerLines,
         bassClef, chords, leftHand, handsTogether, steadyBeat, dottedRhythm

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .keySignature: "Key signatures"
        case .accidentals: "Sharps and flats"
        case .handPosition: "Hand position"
        case .leaps: "Skips and leaps"
        case .noteReading: "Reading notes"
        case .ledgerLines: "Ledger lines"
        case .bassClef: "Bass clef"
        case .chords: "Chords"
        case .leftHand: "Left hand"
        case .handsTogether: "Hands together"
        case .steadyBeat: "Steady beat"
        case .dottedRhythm: "Dotted rhythms"
        }
    }

    public var symbol: String {
        switch self {
        case .keySignature: "number"
        case .accidentals: "number.square"
        case .handPosition: "hand.raised.fingers.spread"
        case .leaps: "arrow.up.right"
        case .noteReading: "eyeglasses"
        case .ledgerLines: "line.3.horizontal"
        case .bassClef: "music.note"
        case .chords: "square.stack.3d.up"
        case .leftHand: "hand.point.left"
        case .handsTogether: "hands.clap"
        case .steadyBeat: "metronome"
        case .dottedRhythm: "music.quarternote.3"
        }
    }

    /// What the coach says when it notices this pattern.
    public var noticed: String {
        switch self {
        case .keySignature: "I noticed the sharps and flats in the key signature keep slipping. They count for the whole piece, not just where they're written!"
        case .accidentals: "Sharps and flats written next to a note keep catching you out. They last until the end of the bar."
        case .handPosition: "Your fingers keep landing on the note next door. Let's lock in the hand position so each finger knows its key."
        case .leaps: "Steps are great, but the skips and jumps are tricky. Let's practise looking for the gap between notes."
        case .noteReading: "A few notes on the staff keep fooling you. Let's read them slowly together."
        case .ledgerLines: "The notes on little extra lines above and below the staff are tricky. Let's count those lines."
        case .bassClef: "Bass clef notes are the hard ones for you right now. Remember: Good Boys Do Fine Always."
        case .chords: "Chords are dropping a note. Let's get all three fingers down at once."
        case .leftHand: "Your left hand is a bit behind your right. Let's give it some practice of its own."
        case .handsTogether: "Each hand is fine on its own, but together they get muddled. Let's put them together slowly."
        case .steadyBeat: "Your beat is wobbling a little. Let's lock in with the metronome dots."
        case .dottedRhythm: "Dotted rhythms keep coming out even. Long-short, long-short!"
        }
    }

    /// Plays best in Play mode (timing skills) rather than Learn mode.
    public var isTiming: Bool { self == .steadyBeat || self == .dottedRhythm }
}

/// One step as the kid played it.
public struct SkillAttempt: Codable, Sendable, Equatable {
    public var date: Date
    public var lessonID: String
    /// Notes the step asked for.
    public var expected: [Int]
    /// Wrong notes heard before it was played right (empty = clean).
    public var heard: [Int]
    /// Hands the step used ("right", "left", or both).
    public var hands: [String]
    /// The key signature (sharps positive, flats negative).
    public var keySignature: Int
    /// The notes of the step before (for leaps).
    public var previous: [Int]
    /// The step's note is dotted.
    public var dotted: Bool
    /// Play mode only: seconds early (negative) or late; `missed` if never played.
    public var timing: Double?
    public var missed: Bool

    public init(date: Date, lessonID: String, expected: [Int], heard: [Int] = [], hands: [String],
                keySignature: Int = 0, previous: [Int] = [], dotted: Bool = false,
                timing: Double? = nil, missed: Bool = false) {
        self.date = date; self.lessonID = lessonID; self.expected = expected; self.heard = heard
        self.hands = hands; self.keySignature = keySignature; self.previous = previous
        self.dotted = dotted; self.timing = timing; self.missed = missed
    }

    /// The attempt for step `index` of `lesson`.
    public static func step(_ index: Int, of lesson: Lesson, steps: [LessonStep], heard: Set<Int> = [],
                            timing: Double? = nil, missed: Bool = false, date: Date = Date()) -> SkillAttempt? {
        guard steps.indices.contains(index) else { return nil }
        let step = steps[index]
        let events = step.eventIndexes.compactMap { lesson.events.indices.contains($0) ? lesson.events[$0] : nil }
        let hands = Set(events.map(\.hand.rawValue)).sorted()
        let dotted = events.contains { [0.75, 1.5, 3, 0.375].contains($0.duration) }
        let previous = index > 0 ? Array(steps[index - 1].notes).sorted() : []
        return SkillAttempt(date: date, lessonID: lesson.id, expected: Array(step.notes).sorted(),
                            heard: Array(heard).sorted(), hands: hands, keySignature: lesson.keySignature,
                            previous: previous, dotted: dotted, timing: timing, missed: missed)
    }

    /// Played right first time and (in Play mode) close to the beat.
    public var isClean: Bool { heard.isEmpty && !missed && abs(timing ?? 0) <= SkillCoach.timingTolerance }
}

/// What the model believes about one skill.
public struct SkillState: Sendable, Equatable {
    public var skill: Skill
    /// Chance the skill is mastered (0…1).
    public var mastery: Double
    /// Attempts that told us something about it.
    public var evidence: Int
    /// Slips blamed on it in the last three weeks.
    public var recentSlips: Int
    public var lastSeen: Date?
}

public enum SkillCoach {
    // Knowledge-tracing settings. `slip` is the chance a kid who has the skill
    // still fumbles it; `guess` the chance a kid without it gets it right.
    static let prior = 0.5
    static let learn = 0.04
    static let slip = 0.12
    static let guess = 0.3
    /// Each day without practice, mastery drifts this much back toward the prior.
    static let forgetPerDay = 0.98
    /// Play mode: further from the beat than this counts as a timing slip.
    public static let timingTolerance = 0.12
    /// A skill needs this many recent slips before the coach makes it a focus.
    public static let minimumSlips = 2

    // MARK: What a step exercises

    /// Letter and alteration of `midi` as written in the key.
    static func spelling(_ midi: Int, key: Int) -> (letter: Int, alter: Int, keyAlter: Int) {
        let s = ScoreLayout.spell(midi, preferFlats: key < 0, key: key)
        return (s.letter, s.alter, ScoreLayout.keyAlterations(key)[s.letter] ?? 0)
    }

    /// On a ledger line in the hand's usual clef.
    static func isLedger(_ midi: Int, hand: String) -> Bool {
        hand == "left" ? (midi < 43 || midi > 57) : (midi < 62 || midi > 81)
    }

    /// The biggest jump from the previous step's top note to this one's.
    static func leap(_ a: SkillAttempt) -> Int {
        guard let from = a.previous.max(), let to = a.expected.max() else { return 0 }
        return abs(to - from)
    }

    /// Skills a step gives the kid a chance to show.
    public static func exercised(_ a: SkillAttempt) -> Set<Skill> {
        var out: Set<Skill> = []
        let hand = a.hands.count == 1 ? a.hands[0] : "both"
        for m in a.expected {
            let s = spelling(m, key: a.keySignature)
            if s.keyAlter != 0 && s.alter == s.keyAlter { out.insert(.keySignature) }
            if s.alter != s.keyAlter { out.insert(.accidentals) }
            if isLedger(m, hand: hand == "both" ? (m < 60 ? "left" : "right") : hand) { out.insert(.ledgerLines) }
        }
        if a.hands.contains("left") { out.insert(.bassClef) }
        if a.hands == ["left"] { out.insert(.leftHand) }
        if a.hands.count > 1 || a.hands.contains("both") { out.insert(.handsTogether) }
        if a.expected.count >= 2 && a.hands.count == 1 { out.insert(.chords) }
        if a.expected.count == 1 {
            out.insert(.noteReading)
            if leap(a) >= 5 { out.insert(.leaps) } else if !a.previous.isEmpty { out.insert(.handPosition) }
        }
        if a.timing != nil || a.missed {
            out.insert(.steadyBeat)
            if a.dotted { out.insert(.dottedRhythm) }
        }
        return out
    }

    // MARK: What a slip says

    /// Skills to blame for a slip (empty for a clean attempt).
    public static func blame(_ a: SkillAttempt) -> Set<Skill> {
        var out: Set<Skill> = []
        let leapy = leap(a) >= 5
        let hand = a.hands.count == 1 ? a.hands[0] : "both"
        for h in a.heard {
            guard let e = a.expected.min(by: { abs($0 - h) < abs($1 - h) }) else { continue }
            let d = h - e
            let s = spelling(e, key: a.keySignature)
            let eHand = hand == "both" ? (e < 60 ? "left" : "right") : hand
            // The natural instead of the sharp or flat it should have been.
            let playedNatural = abs(d) == 1 && s.alter != 0 && d == -s.alter
            if playedNatural && s.alter == s.keyAlter {
                out.insert(.keySignature)
            } else if playedNatural || (abs(d) == 1 && s.alter != s.keyAlter) {
                out.insert(.accidentals)
            } else if d != 0 && abs(d) % 12 == 0 {
                // The right note in the wrong octave: a reading slip.
                if isLedger(e, hand: eHand) { out.insert(.ledgerLines) }
                else if eHand == "left" { out.insert(.bassClef) }
                else { out.insert(.noteReading) }
            } else if abs(d) <= 2 {
                out.insert(leapy ? .leaps : .handPosition)
            } else if leapy {
                out.insert(.leaps)
            } else if isLedger(e, hand: eHand) {
                out.insert(.ledgerLines)
            } else {
                out.insert(eHand == "left" ? .bassClef : .noteReading)
            }
        }
        let slipped = !a.heard.isEmpty || a.missed
        if slipped && a.expected.count >= 2 && a.hands.count == 1 { out.insert(.chords) }
        if slipped && a.hands.count > 1 { out.insert(.handsTogether) }
        if slipped && a.hands == ["left"] { out.insert(.leftHand) }
        if a.missed || abs(a.timing ?? 0) > timingTolerance {
            out.insert(.steadyBeat)
            if a.dotted { out.insert(.dottedRhythm) }
        }
        return out
    }

    // MARK: The model

    /// Mastery of every skill, learned from the kid's attempts (any order).
    public static func model(_ attempts: [SkillAttempt], now: Date = Date()) -> [Skill: SkillState] {
        var state: [Skill: SkillState] = [:]
        for skill in Skill.allCases {
            state[skill] = SkillState(skill: skill, mastery: prior, evidence: 0, recentSlips: 0, lastSeen: nil)
        }
        let recent = now.addingTimeInterval(-86_400 * 21)
        for a in attempts.sorted(by: { $0.date < $1.date }) {
            let blamed = blame(a)
            let clean = a.isClean
            // A slip only teaches us about the skills it points at; a clean
            // step is evidence for everything it exercised.
            let touched = clean ? exercised(a) : blamed
            for skill in touched {
                var s = state[skill]!
                if let last = s.lastSeen {
                    let days = max(0, a.date.timeIntervalSince(last) / 86_400)
                    s.mastery = prior + (s.mastery - prior) * pow(forgetPerDay, days)
                }
                let correct = !blamed.contains(skill)
                let p = s.mastery
                let posterior = correct
                    ? p * (1 - slip) / (p * (1 - slip) + (1 - p) * guess)
                    : p * slip / (p * slip + (1 - p) * (1 - guess))
                s.mastery = posterior + (1 - posterior) * learn
                s.evidence += 1
                if !correct && a.date >= recent { s.recentSlips += 1 }
                s.lastSeen = a.date
                state[skill] = s
            }
        }
        return state
    }

    /// The skills to work on next: weakest first, each with enough recent slips
    /// that the coach is sure it's a pattern and not a one-off.
    public static func focus(_ attempts: [SkillAttempt], now: Date = Date(), limit: Int = 2) -> [SkillState] {
        model(attempts, now: now).values
            .filter { $0.recentSlips >= minimumSlips && $0.mastery < 0.6 }
            .sorted { ($0.mastery, -$0.recentSlips, $0.skill.rawValue) < ($1.mastery, -$1.recentSlips, $1.skill.rawValue) }
            .prefix(limit).map { $0 }
    }

    /// Skills that are clearly solid (for encouragement).
    public static func strengths(_ attempts: [SkillAttempt], now: Date = Date()) -> [SkillState] {
        model(attempts, now: now).values
            .filter { $0.evidence >= 10 && $0.mastery >= 0.85 }
            .sorted { $0.mastery > $1.mastery }
    }

    /// The key the kid most often slipped in for a skill (for key-signature drills).
    public static func usualKey(for skill: Skill, in attempts: [SkillAttempt]) -> Int {
        var counts: [Int: Int] = [:]
        for a in attempts where a.keySignature != 0 && blame(a).contains(skill) { counts[a.keySignature, default: 0] += 1 }
        return counts.max { ($0.value, -abs($0.key)) < ($1.value, -abs($1.key)) }?.key ?? 1
    }

    // MARK: Practice pieces

    public static let idPrefix = "coach-"

    /// A practice piece aimed at `skill`. `key` matters for key signatures.
    public static func id(_ skill: Skill, key: Int = 0, day: String) -> String {
        // The key is stored as key + 10 so a flat key's minus sign can't
        // clash with the dashes between the parts.
        "\(idPrefix)\(skill.rawValue)-\(key + 10)-\(day)"
    }

    public static func lesson(id: String) -> Lesson? {
        guard id.hasPrefix(idPrefix) else { return nil }
        let parts = id.dropFirst(idPrefix.count).split(separator: "-", maxSplits: 2).map(String.init)
        guard parts.count == 3, let skill = Skill(rawValue: parts[0]), let stored = Int(parts[1]) else { return nil }
        return drill(skill, key: stored - 10, seed: Studio.seed(parts[2]), id: id)
    }

    /// Builds the piece. Seeded, so the same day gives the same piece.
    static func drill(_ skill: Skill, key: Int, seed: UInt64, id: String) -> Lesson {
        var rng = SplitMix(seed: seed &+ UInt64(skill.rawValue.count))
        func pick<T>(_ a: [T]) -> T { a[Int(rng.next() % UInt64(a.count))] }

        var hand: Hand = .right
        var lessonKey = 0
        var pool: [Int] = [60, 62, 64, 65, 67]
        var target: Set<Int> = []
        var fingers: [Int: Int] = [60: 1, 62: 2, 64: 3, 65: 4, 67: 5]
        var stepwise = false, leaps = false
        var events: [LessonEvent] = []
        var tempo = 72.0
        var summary = ""

        switch skill {
        case .keySignature:
            lessonKey = key == 0 ? 1 : max(-4, min(4, key))
            // Five notes of the major scale around the first altered note.
            let tonic = ((lessonKey * 7) % 12 + 12) % 12
            let scale = [0, 2, 4, 5, 7, 9, 11].map { (tonic + $0) % 12 }
            let altered = scale.first { pc in
                let s = spelling(60 + pc, key: lessonKey)
                return s.keyAlter != 0 && s.alter == s.keyAlter
            } ?? 6
            let centre = 60 + altered
            let inScale = (centre - 7...centre + 7).filter { scale.contains($0 % 12) }
            let i = inScale.firstIndex(of: centre) ?? 2
            pool = Array(inScale[max(0, i - 2)...min(inScale.count - 1, i + 2)])
            target = [centre]
            fingers = [:]
            stepwise = true
            let sp = spelling(centre, key: lessonKey)
            let name = ["C", "D", "E", "F", "G", "A", "B"][sp.letter] + (sp.alter > 0 ? "♯" : "♭")
            summary = "Every \(name) comes from the key signature. Don't forget it!"
        case .accidentals:
            pool = [60, 62, 64, 65, 66, 67]
            target = [66]
            fingers = [:]
            stepwise = true
            summary = "Watch for the sharp: it lasts to the end of the bar"
        case .handPosition:
            stepwise = true
            summary = "Thumb on C, one finger per key. Use the finger numbers!"
        case .leaps:
            leaps = true
            summary = "Skips and jumps: look at the gap before you play"
        case .noteReading:
            pool = [64, 65, 67, 69, 71, 72, 74, 76, 77]
            fingers = [:]
            summary = "Notes all over the staff: say each name, then play"
        case .ledgerLines:
            pool = [55, 57, 59, 60, 62]
            target = [55, 57, 59, 60]
            fingers = [:]
            stepwise = true
            summary = "Count the little lines below the staff"
        case .bassClef, .leftHand:
            hand = .left
            pool = [48, 50, 52, 53, 55]
            fingers = [48: 5, 50: 4, 52: 3, 53: 2, 55: 1]
            stepwise = skill == .leftHand
            summary = skill == .leftHand ? "Left hand on its own: pinky on C" : "Bass clef notes: Good Boys Do Fine Always"
        case .chords:
            let shapes: [[Int]] = [[60, 64, 67], [60, 65, 69], [59, 62, 67], [60, 64, 67]]
            for (i, chord) in shapes.enumerated() {
                events.append(LessonEvent(beat: Double(i) * 2, duration: 2, notes: chord, hand: .right, fingers: [1, 3, 5]))
            }
            for (i, chord) in shapes.enumerated() {
                events.append(LessonEvent(beat: 8 + Double(i) * 2, duration: 2, notes: chord, hand: .right, fingers: [1, 3, 5]))
            }
            summary = "C, F and G chords: all three fingers down together"
        case .handsTogether:
            var b = 0.0
            for bar in 0..<3 {
                let rh = (0..<4).map { _ in pick([64, 65, 67]) }
                for (i, m) in rh.enumerated() {
                    events.append(LessonEvent(beat: b + Double(i), duration: 1, notes: [m], hand: .right))
                }
                // The left hand holds a low note under the right, never an
                // octave (or octave and a fifth) below what the right plays.
                let safe = [48, 43, 45].filter { l in
                    let r = rh[0]
                    return (r - l) % 12 != 0 && ![19, 24, 31].contains(r - l)
                }
                events.append(LessonEvent(beat: b, duration: bar == 2 ? 4 : 2, notes: [safe.first ?? 43], hand: .left))
                if bar < 2 {
                    let r = rh[2]
                    let l2 = [43, 45, 48].first { (r - $0) % 12 != 0 && ![19, 24, 31].contains(r - $0) } ?? 45
                    events.append(LessonEvent(beat: b + 2, duration: 2, notes: [l2], hand: .left))
                }
                b += 4
            }
            hand = .both
            summary = "Right hand moves, left hand holds. Slowly!"
        case .steadyBeat:
            var b = 0.0
            let pattern: [Double] = [1, 1, 2, 1, 1, 1, 1, 2, 2, 1, 1, 2]
            var last = 64
            for d in pattern {
                let options = pool.filter { abs($0 - last) <= 2 && $0 != last }
                last = pick(options.isEmpty ? pool : options)
                events.append(LessonEvent(beat: b, duration: d, notes: [last], hand: .right, fingers: fingers[last].map { [$0] }))
                b += d
            }
            tempo = 80
            summary = "Play mode: land each note right on the dot"
        case .dottedRhythm:
            var b = 0.0
            var last = 64
            for bar in 0..<3 {
                let lengths: [Double] = bar == 2 ? [1.5, 0.5, 2] : [1.5, 0.5, 1.5, 0.5]
                for d in lengths {
                    let options = pool.filter { abs($0 - last) <= 2 }
                    last = pick(options.isEmpty ? pool : options)
                    events.append(LessonEvent(beat: b, duration: d, notes: [last], hand: .right, fingers: fingers[last].map { [$0] }))
                    b += d
                }
            }
            tempo = 66
            summary = "Long-short, long-short: hold the dotted note"
        }

        if events.isEmpty {
            // Twelve quarter notes from the pool, then a held note: four bars.
            var notes: [Int] = []
            var last = pool[pool.count / 2]
            for i in 0..<12 {
                var options = pool
                if stepwise { options = pool.filter { abs($0 - last) <= 2 && $0 != last } }
                if leaps { options = pool.filter { abs($0 - last) >= 4 } }
                // Make sure the target notes come up often.
                if !target.isEmpty, i % 2 == 1 {
                    let near = options.filter(target.contains)
                    if !near.isEmpty { options = near }
                }
                last = pick(options.isEmpty ? pool : options)
                notes.append(last)
            }
            notes.append(pool.contains(60) ? 60 : (pool.contains(48) ? 48 : pool[0]))
            events = notes.enumerated().map { i, m in
                LessonEvent(beat: Double(i), duration: i == notes.count - 1 ? 4 : 1, notes: [m], hand: hand,
                            fingers: fingers[m].map { [$0] })
            }
        }

        return Lesson(id: id, title: "Pattern practice: \(skill.title)", summary: summary, order: 0, tempo: tempo,
                      timeSignature: [4, 4], keySignature: lessonKey, hands: hand, events: events,
                      kind: .practice, concept: nil)
    }
}

// MARK: - Turning a finished run into attempts

extension SkillCoach {
    /// One attempt per step of a finished wait-mode run. `slips` holds what
    /// was heard instead at each step that needed another try.
    public static func attempts(_ lesson: Lesson, slips: [Int: Set<Int>], upTo end: Int? = nil,
                                date: Date = Date()) -> [SkillAttempt] {
        let steps = WaitModeSession.steps(for: lesson)
        let last = min(end ?? steps.count, steps.count)
        return (0..<last).compactMap { SkillAttempt.step($0, of: lesson, steps: steps, heard: slips[$0] ?? [], date: date) }
    }

    /// One attempt per judged step of a timed (Play mode) run.
    public static func attempts(_ session: PlayModeSession, date: Date = Date()) -> [SkillAttempt] {
        session.steps.indices.compactMap { i in
            guard let j = session.judgements[i] else { return nil }
            return SkillAttempt.step(i, of: session.lesson, steps: session.steps,
                                     timing: session.offsets[i], missed: j == .missed, date: date)
        }
    }
}
