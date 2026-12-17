import Foundation

// The Studio: the kid's buddy acting as a real piano teacher.
//
// A good teacher does more than hand out lessons. Every week they check
// last week's homework, teach something new and set new homework. Every
// day they expect a short, varied practice: warm-up technique, the new
// piece, a polish of an old one, a little sight reading, ear training,
// theory, and something fun. They don't move on until a piece is really
// learned, and they bring old pieces back so they stay in the fingers.
// When a level's requirements are met, they put the student in for the
// exam.
//
// This file does all of that as pure logic over the kid's play records,
// so it can be tested without the app. Exam levels follow the shape of the
// Royal Conservatory (RCM) Certificate Program: repertoire, technique,
// ear tests and sight reading at each level. It uses its own public-domain
// pieces, not RCM's syllabus books, and it cannot hear dynamics, touch or
// pedalling, which a real examiner also marks.

// MARK: - Exam levels

public enum ExamLevel: String, CaseIterable, Sendable, Identifiable, Comparable, Codable {
    case prepA, prepB, level1, level2, level3

    public var id: String { rawValue }

    public static func < (a: ExamLevel, b: ExamLevel) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    public var name: String {
        switch self {
        case .prepA: "Preparatory A"
        case .prepB: "Preparatory B"
        case .level1: "Level 1"
        case .level2: "Level 2"
        case .level3: "Level 3"
        }
    }

    /// The course stages whose lessons belong to this level.
    public var stageNames: [String] {
        switch self {
        case .prepA: ["First Steps", "Prep A"]
        case .prepB: ["Prep B"]
        case .level1: ["Level 1"]
        case .level2: ["Level 2"]
        case .level3: ["Level 3"]
        }
    }

    public var next: ExamLevel? {
        let all = Self.allCases
        let i = all.firstIndex(of: self)!
        return i + 1 < all.count ? all[i + 1] : nil
    }

    /// Course lessons at this level, in order.
    public var lessonIDs: [String] {
        Course.stages.filter { stageNames.contains($0.name) }.flatMap(\.units).flatMap(\.lessonIDs)
    }

    /// The pieces (song lessons) at this level: the repertoire to choose from.
    public var repertoire: [String] {
        let byID = Dictionary(LessonLibrary.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return lessonIDs.filter { byID[$0]?.lessonKind == .song }
    }

    /// How many pieces must be polished before the exam (RCM asks for a few
    /// list pieces plus studies at each level).
    public var piecesNeeded: Int { min(self >= .level1 ? 6 : 5, repertoire.count) }

    /// Typical time to reach this level from the one before, practising
    /// 15–20 minutes most days. Shown to parents so expectations are honest.
    public var typicalMonths: ClosedRange<Int> {
        switch self {
        case .prepA: 4...8
        case .prepB: 4...8
        case .level1: 6...12
        case .level2: 9...12
        case .level3: 9...15
        }
    }
}

// MARK: - Technique

/// Technique drills: five-finger patterns, scales, triads and arpeggios, at
/// a target speed. Each one is a small lesson that Play mode can judge, so
/// "passed" means right notes, in time, at speed.
public enum Technique {
    struct Key {
        let name: String
        let pc: Int            // pitch class of the tonic
        let minor: Bool
        let keySignature: Int
        /// Scale fingering for one octave going up (8 notes).
        let rh: [Int]
        let lh: [Int]
    }

    static let keys: [String: Key] = [
        "C": Key(name: "C major", pc: 0, minor: false, keySignature: 0, rh: [1, 2, 3, 1, 2, 3, 4, 5], lh: [5, 4, 3, 2, 1, 3, 2, 1]),
        "G": Key(name: "G major", pc: 7, minor: false, keySignature: 1, rh: [1, 2, 3, 1, 2, 3, 4, 5], lh: [5, 4, 3, 2, 1, 3, 2, 1]),
        "D": Key(name: "D major", pc: 2, minor: false, keySignature: 2, rh: [1, 2, 3, 1, 2, 3, 4, 5], lh: [5, 4, 3, 2, 1, 3, 2, 1]),
        "F": Key(name: "F major", pc: 5, minor: false, keySignature: -1, rh: [1, 2, 3, 4, 1, 2, 3, 4], lh: [5, 4, 3, 2, 1, 3, 2, 1]),
        "Am": Key(name: "A minor", pc: 9, minor: true, keySignature: 0, rh: [1, 2, 3, 1, 2, 3, 4, 5], lh: [5, 4, 3, 2, 1, 3, 2, 1]),
        "Em": Key(name: "E minor", pc: 4, minor: true, keySignature: 1, rh: [1, 2, 3, 1, 2, 3, 4, 5], lh: [5, 4, 3, 2, 1, 3, 2, 1]),
        "Dm": Key(name: "D minor", pc: 2, minor: true, keySignature: -1, rh: [1, 2, 3, 1, 2, 3, 4, 5], lh: [5, 4, 3, 2, 1, 3, 2, 1]),
    ]

    enum Pattern: String { case fiveFinger = "five", triad, scale, scale2 = "scale2", arpeggio = "arp" }

    struct Spec {
        let pattern: Pattern
        let key: String
        let hand: Hand
        let tempo: Double
    }

    /// The technique requirements of each level.
    static func specs(_ level: ExamLevel) -> [Spec] {
        func both(_ p: Pattern, _ keys: [String], _ tempo: Double) -> [Spec] {
            keys.flatMap { k in [Spec(pattern: p, key: k, hand: .right, tempo: tempo),
                                 Spec(pattern: p, key: k, hand: .left, tempo: tempo)] }
        }
        switch level {
        case .prepA:
            return both(.fiveFinger, ["C", "G"], 80) + [Spec(pattern: .triad, key: "C", hand: .right, tempo: 80)]
        case .prepB:
            return both(.fiveFinger, ["F", "Am", "Dm"], 90) + both(.triad, ["C", "G"], 90)
        case .level1:
            return both(.scale, ["C", "G", "F", "Am"], 100) + both(.triad, ["F", "Am"], 100)
        case .level2:
            return both(.scale, ["D", "Em", "Dm"], 112) + both(.arpeggio, ["C", "G"], 90)
        case .level3:
            return both(.scale2, ["C", "G", "F"], 112) + both(.arpeggio, ["D", "Am", "F"], 100)
        }
    }

    static func id(_ level: ExamLevel, _ s: Spec) -> String {
        "tech-\(level.rawValue)-\(s.pattern.rawValue)-\(s.key)-\(s.hand == .left ? "lh" : "rh")"
    }

    /// The drills for a level, as Play-mode lessons.
    public static func drills(for level: ExamLevel) -> [Lesson] {
        specs(level).enumerated().compactMap { i, s in lesson(level, s, order: 9000 + i) }
    }

    public static func lesson(id: String) -> Lesson? {
        for level in ExamLevel.allCases {
            if let l = drills(for: level).first(where: { $0.id == id }) { return l }
        }
        return nil
    }

    /// Scale degrees (semitones above the tonic) for a major or natural-minor scale.
    static func scale(minor: Bool) -> [Int] { minor ? [0, 2, 3, 5, 7, 8, 10, 12] : [0, 2, 4, 5, 7, 9, 11, 12] }

    static func lesson(_ level: ExamLevel, _ s: Spec, order: Int) -> Lesson? {
        guard let key = keys[s.key] else { return nil }
        let left = s.hand == .left
        // Right hand around middle C, left hand an octave lower.
        let rhTonic = key.pc <= 7 ? 60 + key.pc : 48 + key.pc
        let tonic = left ? rhTonic - 12 : rhTonic
        let steps = scale(minor: key.minor)
        var notes: [[Int]] = []
        var fingers: [[Int]] = []
        let handName = left ? "left hand" : "right hand"
        let title: String
        switch s.pattern {
        case .fiveFinger:
            let up = Array(steps.prefix(5))
            let path = up + up.dropLast().reversed()            // 0 1 2 3 4 3 2 1 0
            notes = path.map { [tonic + $0] }
            let f = left ? [5, 4, 3, 2, 1] : [1, 2, 3, 4, 5]
            fingers = (Array(0...4) + Array((0...3).reversed())).map { [f[$0]] }
            title = "\(key.name) five-finger pattern, \(handName)"
        case .triad:
            let chord = [tonic, tonic + steps[2], tonic + steps[4]]
            // Broken up, broken down, then solid.
            let f = left ? [5, 3, 1] : [1, 3, 5]
            notes = [[chord[0]], [chord[1]], [chord[2]], [chord[1]], [chord[0]], chord]
            fingers = [[f[0]], [f[1]], [f[2]], [f[1]], [f[0]], f]
            title = "\(key.name) triad, broken and solid, \(handName)"
        case .scale, .scale2:
            let octaves = s.pattern == .scale2 ? 2 : 1
            var up: [Int] = []
            var fu: [Int] = []
            let pattern = left ? key.lh : key.rh
            for o in 0..<octaves {
                for (i, st) in steps.dropLast().enumerated() {
                    up.append(tonic + st + 12 * o)
                    // In the second octave the left hand starts on its thumb (it
                    // crossed over from the first octave's top).
                    fu.append(left && o > 0 && i == 0 ? 1 : pattern[i])
                }
            }
            up.append(tonic + 12 * octaves)
            fu.append(pattern[7])
            let down = Array(up.dropLast().reversed())
            let fd = Array(fu.dropLast().reversed())
            notes = (up + down).map { [$0] }
            fingers = (fu + fd).map { [$0] }
            title = "\(key.name) scale, \(octaves == 2 ? "two octaves" : "one octave"), \(handName)"
        case .arpeggio:
            let arp = [0, steps[2], steps[4], 12]
            let up = arp.map { tonic + $0 }
            let f = left ? [5, 4, 2, 1] : [1, 2, 3, 5]
            notes = (up + up.dropLast().reversed()).map { [$0] }
            fingers = (f + f.dropLast().reversed()).map { [$0] }
            title = "\(key.name) arpeggio, \(handName)"
        }
        // Quarter notes; the last note held to fill the bar.
        var events: [LessonEvent] = []
        var beat = 0.0
        for (i, n) in notes.enumerated() {
            let last = i == notes.count - 1
            var d = 1.0
            if last {
                let remaining = 4 - beat.truncatingRemainder(dividingBy: 4)
                d = remaining == 3 ? 2 : remaining     // 3 beats: a half note, then a rest
            }
            events.append(LessonEvent(beat: beat, duration: d, notes: n, hand: s.hand, fingers: fingers[i]))
            beat += d
        }
        let rest = 4 - beat.truncatingRemainder(dividingBy: 4)
        if rest > 0 && rest < 4 {
            events.append(LessonEvent(beat: beat, duration: rest, notes: [], hand: s.hand))
        }
        return Lesson(id: id(level, s), title: title, summary: "Technique for \(level.name), at \(Int(s.tempo)) beats a minute.",
                      order: order, tempo: s.tempo, timeSignature: [4, 4], keySignature: key.keySignature,
                      hands: s.hand, events: events, kind: .practice, concept: nil)
    }
}

// MARK: - Sight reading

/// A new little piece every day, made for the kid's level, played once at
/// first sight (in Learn mode). Same id, same piece.
public enum SightReading {
    public static func id(_ level: ExamLevel, day: String) -> String { "sight-\(level.rawValue)-\(day)" }

    public static func lesson(id: String) -> Lesson? {
        let parts = id.split(separator: "-", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "sight", let level = ExamLevel(rawValue: parts[1]) else { return nil }
        return make(level, seed: Studio.seed(parts[2]), id: id)
    }

    struct Spec {
        let keys: [(pc: Int, sig: Int)]
        let bars: Int
        let threeFour: Bool
        let rhythms: [[Double]]
        let leftHand: Bool
    }

    static func spec(_ level: ExamLevel) -> Spec {
        let simple: [[Double]] = [[1, 1, 1, 1], [2, 1, 1], [1, 1, 2], [2, 2]]
        let eighths: [[Double]] = simple + [[1, 0.5, 0.5, 1, 1], [0.5, 0.5, 1, 2]]
        let dotted: [[Double]] = eighths + [[1.5, 0.5, 1, 1], [1.5, 0.5, 2]]
        switch level {
        case .prepA: return Spec(keys: [(0, 0)], bars: 4, threeFour: false, rhythms: simple, leftHand: false)
        case .prepB: return Spec(keys: [(0, 0), (7, 1)], bars: 4, threeFour: true, rhythms: simple, leftHand: true)
        case .level1: return Spec(keys: [(0, 0), (7, 1), (5, -1)], bars: 4, threeFour: true, rhythms: eighths, leftHand: true)
        case .level2: return Spec(keys: [(0, 0), (7, 1), (5, -1), (2, 2)], bars: 6, threeFour: true, rhythms: dotted, leftHand: true)
        case .level3: return Spec(keys: [(0, 0), (7, 1), (5, -1), (2, 2)], bars: 8, threeFour: true, rhythms: dotted, leftHand: true)
        }
    }

    static func make(_ level: ExamLevel, seed: UInt64, id: String) -> Lesson {
        var rng = LessonRandom(seed: seed)
        let sp = spec(level)
        let key = sp.keys.randomElement(using: &rng)!
        let threeFour = sp.threeFour && Bool.random(using: &rng) && Bool.random(using: &rng)
        let left = sp.leftHand && Bool.random(using: &rng)
        let tonic = (key.pc <= 7 ? 60 + key.pc : 48 + key.pc) - (left ? 12 : 0)
        let major = [0, 2, 4, 5, 7]                 // a five-finger position
        let rhythms: [[Double]] = threeFour ? [[1, 1, 1], [2, 1], [1, 2]] : sp.rhythms
        var events: [LessonEvent] = []
        var degree = Int.random(in: 0...2, using: &rng)
        var beat = 0.0
        for b in 0..<sp.bars {
            let last = b == sp.bars - 1
            let pattern = last ? (threeFour ? [1, 2] : [1, 1, 2]) : rhythms.randomElement(using: &rng)!
            for (i, d) in pattern.enumerated() {
                if last && i == pattern.count - 1 {
                    degree = 0                       // end on the home note
                } else if !(b == 0 && i == 0) {
                    // Mostly steps, sometimes a skip, never off the position.
                    let moves = [-1, 1, -1, 1, -2, 2, 0]
                    var next = degree + moves.randomElement(using: &rng)!
                    if next < 0 || next > 4 { next = degree + (degree < 2 ? 1 : -1) }
                    degree = next
                }
                let midi = tonic + major[degree]
                let finger = left ? 5 - degree : degree + 1
                events.append(LessonEvent(beat: beat, duration: d, notes: [midi], hand: left ? .left : .right,
                                          fingers: [finger]))
                beat += d
            }
        }
        return Lesson(id: id, title: "Sight reading", summary: "Play it once, at first sight. Look ahead!",
                      order: 9500, tempo: 72, timeSignature: threeFour ? [3, 4] : [4, 4], keySignature: key.sig,
                      hands: left ? .left : .right, events: events, kind: .practice, concept: nil)
    }
}

// MARK: - Ear and theory drills

/// A short run of ear tests (clap-back, playback, pitch) and theory
/// questions, done with the buddy like a lesson.
public enum StudioDrill {
    public static func id(_ level: ExamLevel, day: String, exam: Bool = false) -> String {
        "drill-\(level.rawValue)-\(exam ? "exam" : day)"
    }

    /// The lesson shell and its challenges, from the id.
    public static func make(id: String) -> (lesson: Lesson, challenges: [Challenge])? {
        let parts = id.split(separator: "-", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "drill", let level = ExamLevel(rawValue: parts[1]) else { return nil }
        let exam = parts[2] == "exam"
        var rng = LessonRandom(seed: Studio.seed(parts[2]) &+ UInt64(level.rawValue.count))
        let shell = Lesson(id: id, title: exam ? "\(level.name) ear tests" : "Ear and theory",
                           summary: exam ? "Like the real exam: clap-back, playback and pitch." : "Train your ears and brain.",
                           order: 9600, tempo: 80, timeSignature: [4, 4], keySignature: 0, hands: .right,
                           events: [LessonEvent(beat: 0, duration: 4, notes: [60], hand: .right)], kind: .practice)
        var out: [Challenge] = []
        func add(_ c: Challenge) { var c = c; c.id = out.count; out.append(c) }

        // 1. Clap-back: echo a rhythm on one key.
        let sp = SightReading.spec(level)
        let bars = level >= .level1 ? 2 : 1
        var beats: [Double] = []
        var t = 0.0
        for _ in 0..<bars {
            let r = sp.rhythms.randomElement(using: &rng)!
            for d in r { beats.append(t); t += d }
        }
        add(Challenge(id: 0, kind: .rhythmEcho, phrase: Teacher.single(shell, notes: [60], hand: .right),
                      choices: [], answer: 60, rhythm: beats,
                      prompt: "Ear test 1, clap-back: listen to my rhythm, then tap it back on C."))

        // 2. Playback: copy a short tune by ear, starting on C.
        let length: Int = switch level {
        case .prepA: 3
        case .prepB: 4
        case .level1: 5
        case .level2: 6
        case .level3: 7
        }
        let scale = [60, 62, 64, 65, 67]
        var degree = 0
        var tune: [LessonEvent] = []
        for i in 0..<length {
            if i > 0 {
                var next = degree + [-1, 1, 1, -1, 2, -2].randomElement(using: &rng)!
                if next < 0 || next > 4 { next = degree + (degree < 2 ? 1 : -1) }
                degree = next
            }
            tune.append(LessonEvent(beat: Double(i), duration: 1, notes: [scale[degree]], hand: .right))
        }
        let pad = (4 - length % 4) % 4
        if pad > 0 { tune.append(LessonEvent(beat: Double(length), duration: Double(pad), notes: [], hand: .right)) }
        var tunePhrase = shell
        tunePhrase.events = tune
        add(Challenge(id: 0, kind: .copyByEar, phrase: tunePhrase, choices: [], answer: nil,
                      prompt: "Ear test 2, playback: I'll play a little tune starting on C. Play it back."))

        // 3. Pitch: which key was it? More choices at higher levels.
        let pool: [Int] = level >= .level2 ? [60, 62, 64, 65, 67, 69, 71, 72] : [60, 62, 64, 65, 67]
        let count = level >= .level1 ? 4 : 3
        let choices = Array(pool.shuffled(using: &rng).prefix(count)).sorted()
        let answer = choices.randomElement(using: &rng)!
        add(Challenge(id: 0, kind: .whichNote, phrase: Teacher.single(shell, notes: [answer], hand: .right),
                      choices: choices, answer: answer,
                      prompt: "Ear test 3: I'll play one of the glowing keys. Which one?"))

        // 4–5. Theory: questions on ideas taught up to this level.
        if !exam {
            let taught = Set(ExamLevel.allCases.filter { $0 <= level }.flatMap(\.lessonIDs))
            let concepts = LessonLibrary.all
                .filter { taught.contains($0.id) && $0.lessonKind == .learn }
                .compactMap { Concepts.concept($0.concept) }
            var asked = 0
            for concept in concepts.shuffled(using: &rng) where asked < 2 {
                guard let q = concept.drill.quizzes.randomElement(using: &rng) else { continue }
                var c = Challenge(id: 0, kind: .quiz, phrase: shell, choices: [], answer: q.2,
                                  prompt: "Theory: \(q.0)")
                c.options = q.1
                add(c)
                asked += 1
            }
        }
        return (shell, out)
    }
}

// MARK: - The teacher's records

/// What the studio knows about one piece (or drill) from the play records.
public struct PieceProgress: Sendable, Equatable {
    public var learned = false              // finished with the teacher or in Learn mode
    public var bestPlay75 = 0               // best Play-mode stars at 75% or more
    public var bestPlay100 = 0              // best Play-mode stars at full speed
    public var lastPlayed: Date?
    /// Days on which it was played well at full speed (for spaced review).
    public var goodDays = 0

    /// Polished: two stars or more in Play mode at full speed.
    public var polished: Bool { bestPlay100 >= 2 }
    /// Ready to speed up: two stars at 75%.
    public var steady: Bool { bestPlay75 >= 2 || polished }
}

public enum Studio {
    /// A stable seed from a string (dates, ids).
    public static func seed(_ s: String) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h
    }

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func progress(_ records: [PlayRecord], calendar: Calendar = .current) -> [String: PieceProgress] {
        var out: [String: PieceProgress] = [:]
        var goodDays: [String: Set<Date>] = [:]
        for r in records {
            var p = out[r.lessonID] ?? PieceProgress()
            if r.mode == "play" {
                let tempo = r.tempoPercent ?? 100
                if tempo >= 75 { p.bestPlay75 = max(p.bestPlay75, r.stars) }
                if tempo >= 100 {
                    p.bestPlay100 = max(p.bestPlay100, r.stars)
                    if r.stars >= 2 { goodDays[r.lessonID, default: []].insert(calendar.startOfDay(for: r.date)) }
                }
            } else if (r.mode == nil || r.mode == "teach" || r.mode == "placed") && r.stars > 0 {
                p.learned = true
            }
            if r.isLesson { p.lastPlayed = max(p.lastPlayed ?? .distantPast, r.date) }
            out[r.lessonID] = p
        }
        for (id, days) in goodDays { out[id]?.goodDays = days.count }
        return out
    }

    // MARK: Level readiness

    public struct Readiness: Sendable, Equatable {
        public var level: ExamLevel
        public var piecesPolished: Int
        public var piecesNeeded: Int
        public var techniquePassed: Int
        public var techniqueTotal: Int
        public var goodEarDrills: Int
        public var goodSightReads: Int
        public static let drillsNeeded = 3
        public var lessonsDone: Int
        public var lessonsTotal: Int

        /// 0...1 across all requirements.
        public var fraction: Double {
            let parts: [Double] = [
                Double(lessonsDone) / Double(max(1, lessonsTotal)),
                Double(piecesPolished) / Double(max(1, piecesNeeded)),
                Double(techniquePassed) / Double(max(1, techniqueTotal)),
                Double(min(goodEarDrills, Self.drillsNeeded)) / Double(Self.drillsNeeded),
                Double(min(goodSightReads, Self.drillsNeeded)) / Double(Self.drillsNeeded),
            ]
            return parts.map { min(1, $0) }.reduce(0, +) / Double(parts.count)
        }

        /// Everything in place for a mock exam.
        public var readyForExam: Bool { fraction >= 0.999 }
    }

    public static func readiness(_ level: ExamLevel, records: [PlayRecord], calendar: Calendar = .current) -> Readiness {
        let prog = progress(records, calendar: calendar)
        let pieces = level.repertoire.filter { prog[$0]?.polished == true }.count
        let tech = Technique.drills(for: level)
        let passed = tech.filter { prog[$0.id]?.polished == true }.count
        // Distinct daily drills only: replaying today's (or the fixed mock-exam
        // piece) over and over must not tick the requirement in one sitting.
        func distinctGood(_ prefix: String) -> Int {
            Set(records.filter {
                $0.lessonID.hasPrefix(prefix) && !$0.lessonID.hasSuffix("-exam") && $0.accuracy >= 0.7
            }.map(\.lessonID)).count
        }
        let ear = distinctGood("drill-\(level.rawValue)-")
        let sight = distinctGood("sight-\(level.rawValue)-")
        let done = level.lessonIDs.filter { prog[$0]?.learned == true }.count
        return Readiness(level: level, piecesPolished: pieces, piecesNeeded: level.piecesNeeded,
                         techniquePassed: passed, techniqueTotal: tech.count, goodEarDrills: ear,
                         goodSightReads: sight, lessonsDone: done, lessonsTotal: level.lessonIDs.count)
    }

    /// The level being worked on: the first whose mock exam isn't passed yet.
    public static func currentLevel(_ records: [PlayRecord]) -> ExamLevel {
        ExamLevel.allCases.first { !MockExam.passed($0, records: records) } ?? .level3
    }

    // MARK: Weekly homework

    public struct Homework: Sendable, Equatable {
        public struct Item: Sendable, Equatable, Identifiable {
            public enum Kind: String, Sendable { case newLesson, polish, technique, listen }
            public var id: String { "\(kind.rawValue)-\(lessonID)" }
            public var kind: Kind
            public var lessonID: String
            public var title: String
            /// Play mode speed to aim for (polish and technique).
            public var tempoPercent: Int?
            public var goal: String
        }
        public var week: Int
        public var level: ExamLevel
        public var items: [Item]
        /// When this homework week began ("listen" counts only from then).
        public var weekStart: Date? = nil
    }

    /// This week's homework. Worked out from what was done *before* the
    /// week began, so it stays put while the kid works through it.
    public static func homework(records: [PlayRecord], week: Int, weekStart: Date,
                                calendar: Calendar = .current) -> Homework {
        let before = records.filter { $0.date < weekStart }
        let level = currentLevel(before)
        let prog = progress(before, calendar: calendar)
        let byID = Dictionary(LessonLibrary.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var items: [Homework.Item] = []

        // Pieces learned but not polished: polish them (max 2 at a time).
        let unpolished = level.repertoire.filter { prog[$0]?.learned == true && prog[$0]?.polished != true }
        for id in unpolished.prefix(2) {
            let steady = prog[id]?.steady == true
            items.append(.init(kind: .polish, lessonID: id, title: byID[id]?.title ?? id,
                               tempoPercent: steady ? 100 : 75,
                               goal: steady ? "2 stars in Play mode at full speed" : "2 stars in Play mode at 75% speed"))
        }

        // New lessons: the next few in the course. A good teacher doesn't
        // pile on new pieces while two are still rough, so fewer then.
        let next = level.lessonIDs.filter { prog[$0]?.learned != true }
        let newCount = unpolished.count >= 2 ? 1 : 3
        for id in next.prefix(newCount) {
            let l = byID[id]
            let what = l?.lessonKind == .learn ? "Learn the new idea" : (l?.lessonKind == .practice ? "Practise it" : "Learn the piece")
            items.append(.init(kind: .newLesson, lessonID: id, title: l?.title ?? id, tempoPercent: nil,
                               goal: "\(what) with your teacher"))
        }

        // Technique: the next two drills not yet passed.
        for drill in Technique.drills(for: level).filter({ prog[$0.id]?.polished != true }).prefix(2) {
            let steady = prog[drill.id]?.steady == true
            items.append(.init(kind: .technique, lessonID: drill.id, title: drill.title, tempoPercent: steady ? 100 : 75,
                               goal: steady ? "2 stars at \(Int(drill.tempo)) beats a minute" : "2 stars at 75% speed first"))
        }

        // Listening: a story card from this level's music.
        let stories = level.repertoire.compactMap { MusicHistory.story(forLesson: $0) }
        if !stories.isEmpty {
            let s = stories[week % stories.count]
            items.append(.init(kind: .listen, lessonID: s.lessonIDs.first ?? s.id, title: s.name,
                               tempoPercent: nil, goal: "Read the story, then find a recording and listen"))
        }
        return Homework(week: week, level: level, items: items, weekStart: weekStart)
    }

    /// Whether a homework item is done (by now).
    public static func isDone(_ item: Homework.Item, records: [PlayRecord], weekStart: Date? = nil,
                              calendar: Calendar = .current) -> Bool {
        if item.kind == .listen {
            return records.contains { $0.lessonID == item.lessonID && $0.date >= (weekStart ?? .distantPast) && $0.mode != "placed" }
        }
        let p = progress(records, calendar: calendar)[item.lessonID]
        switch item.kind {
        case .newLesson: return p?.learned == true
        case .polish, .technique:
            return (item.tempoPercent ?? 100) >= 100 ? (p?.bestPlay100 ?? 0) >= 2 : (p?.bestPlay75 ?? 0) >= 2
        case .listen: return false
        }
    }

    // MARK: Daily practice

    public struct PracticeItem: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable {
            case technique, fixIt, newLesson, polish, review, sightReading, earAndTheory, fun
        }
        public enum Action: Sendable, Hashable {
            /// With the buddy (TeacherView).
            case teach(String)
            /// Learn mode (waits for each note).
            case learn(String)
            /// Play mode at a speed.
            case play(String, Int)
            /// A custom drill run with the buddy.
            case drill(String)
            /// A mock recital: Play mode at a speed, performed from a bow.
            case perform(String, Int)
            /// A minute of calm breathing (recital day).
            case breathe
            /// A Fix-it mission (its id).
            case fixIt(String)
            case songBook, arcade
        }
        public var id: String { "\(kind.rawValue)-\(target)" }
        public var kind: Kind
        public var title: String
        public var detail: String
        public var minutes: Int
        public var action: Action
        public var done: Bool

        public init(kind: Kind, title: String, detail: String, minutes: Int, action: Action, done: Bool) {
            self.kind = kind; self.title = title; self.detail = detail
            self.minutes = minutes; self.action = action; self.done = done
        }

        var target: String {
            switch action {
            case .teach(let id), .learn(let id), .drill(let id): id
            case .play(let id, let t): "\(id)@\(t)"
            case .perform(let id, let t): "\(id)!\(t)"
            case .breathe: "breathe"
            case .fixIt(let id): id
            case .songBook: "songbook"
            case .arcade: "arcade"
            }
        }

        public var symbol: String {
            switch kind {
            case .technique: "hand.raised.fingers.spread.fill"
            case .fixIt: "ladybug.fill"
            case .newLesson: "sparkles"
            case .polish: "wand.and.stars"
            case .review: "arrow.triangle.2.circlepath"
            case .sightReading: "eye.fill"
            case .earAndTheory: "ear.fill"
            case .fun: "heart.fill"
            }
        }
    }

    /// Today's practice: about 15–20 minutes, varied, homework first.
    public static func dailyPlan(records: [PlayRecord], homework: Homework, favouriteSong: String?,
                                 now: Date, calendar: Calendar = .current) -> [PracticeItem] {
        let today = calendar.startOfDay(for: now)
        let day = dayKey(now, calendar: calendar)
        let todays = records.filter { calendar.startOfDay(for: $0.date) == today }
        let prog = progress(records, calendar: calendar)
        let level = homework.level
        var rng = LessonRandom(seed: seed(day))
        var plan: [PracticeItem] = []

        func doneToday(_ action: PracticeItem.Action) -> Bool {
            switch action {
            case .teach(let id): return todays.contains { $0.lessonID == id && $0.mode == "teach" }
            case .learn(let id): return todays.contains { $0.lessonID == id && $0.mode == nil }
            case .play(let id, let t): return todays.contains { $0.lessonID == id && $0.mode == "play" && ($0.tempoPercent ?? 100) >= t }
            case .drill(let id): return todays.contains { $0.lessonID == id }
            case .perform(let id, let t): return todays.contains { $0.lessonID == id && $0.mode == "recital" && ($0.tempoPercent ?? 100) >= t }
            case .breathe: return todays.contains { $0.lessonID == "breathe" }
            case .fixIt(let id): return todays.contains { $0.lessonID == id && $0.mode == "fixit" && $0.stars >= 3 }
            case .songBook: return todays.contains { $0.isSongBook }
            case .arcade: return todays.contains { $0.isArcade }
            }
        }
        func add(_ kind: PracticeItem.Kind, _ title: String, _ detail: String, _ minutes: Int, _ action: PracticeItem.Action) {
            plan.append(PracticeItem(kind: kind, title: title, detail: detail, minutes: minutes,
                                     action: action, done: doneToday(action)))
        }

        // 1. Warm up with technique: a homework drill, else any not yet passed, else a review one.
        let drills = Technique.drills(for: level)
        let techHW = homework.items.filter { $0.kind == .technique }
        if !techHW.isEmpty {
            let item = techHW[Int(seed(day) % UInt64(techHW.count))]
            add(.technique, item.title, "Warm-up. \(item.goal).", 2, .play(item.lessonID, item.tempoPercent ?? 75))
        } else if let d = drills.randomElement(using: &rng) {
            add(.technique, d.title, "Warm-up. Keep it even and relaxed.", 2, .play(d.id, 100))
        }

        // 1b. A Fix-it mission on the worst trouble spot (if there is one).
        // Today's pick is made from slips before today, so it stays put.
        let before = records.filter { calendar.startOfDay(for: $0.date) < today }
        let squashedToday = todays.first { $0.mode == "fixit" && $0.stars >= 3 }?.lessonID
        if let id = squashedToday ?? FixIt.board(before, now: today, calendar: calendar).open.first.map({ FixIt.missionID($0.spot) }),
           let mission = FixIt.missionLesson(id) {
            add(.fixIt, "Fix-it mission: \(mission.title)", "Three perfect times in a row squashes this bug.", 2, .fixIt(id))
        }

        // 2. Something new from this week's homework (one a day is plenty).
        // (If one was learned today, show that one, ticked: one is enough.)
        if let new = homework.items.first(where: { $0.kind == .newLesson && doneTodayLearned($0.lessonID, todays) })
            ?? homework.items.first(where: { $0.kind == .newLesson && prog[$0.lessonID]?.learned != true }) {
            add(.newLesson, new.title, new.goal, 4, .teach(new.lessonID))
        }

        // 3. Polish this week's piece.
        if let polish = homework.items.first(where: { $0.kind == .polish && !isDone($0, records: records, weekStart: homework.weekStart, calendar: calendar) })
            ?? homework.items.first(where: { $0.kind == .polish }) {
            add(.polish, polish.title, "\(polish.goal). Slow and steady wins.", 3,
                .play(polish.lessonID, polish.tempoPercent ?? 75))
        }

        // 4. Review an old piece so it stays in the fingers (spaced repetition).
        if let review = reviewPick(prog: progress(before, calendar: calendar), now: today, calendar: calendar,
                                   excluding: Set(homework.items.map(\.lessonID))) {
            let title = LessonLibrary.all.first { $0.id == review }?.title ?? review
            add(.review, title, "An old favourite, to keep it sharp.", 2, .play(review, 100))
        }

        // 5. Sight reading: a brand-new little piece, once.
        add(.sightReading, "Sight reading", "A new piece you've never seen. Look ahead and keep going.", 2,
            .learn(SightReading.id(level, day: day)))

        // 6. Ear and theory.
        add(.earAndTheory, "Ear and theory", "Clap-back, playback, pitch, and two quick questions.", 3,
            .drill(StudioDrill.id(level, day: day)))

        // 7. Something fun to finish: their own song, or a game.
        if let song = favouriteSong {
            add(.fun, "Your song: \(song)", "Play along with the song you love.", 3, .songBook)
        } else {
            add(.fun, "Fun finish", "An arcade game, or add a song you love to the Song Book.", 3, .arcade)
        }
        return plan
    }

    private static func doneTodayLearned(_ id: String, _ todays: [PlayRecord]) -> Bool {
        todays.contains { $0.lessonID == id && ($0.mode == "teach" || $0.mode == nil) && $0.stars > 0 }
    }

    /// The most overdue polished piece. A piece comes back after 1, 2, 4,
    /// 8… days, doubling each time it is played well on a new day.
    static func reviewPick(prog: [String: PieceProgress], now: Date, calendar: Calendar,
                           excluding: Set<String>) -> String? {
        let songs = Set(LessonLibrary.all.filter { $0.lessonKind == .song }.map(\.id))
        var best: (id: String, overdue: Double)?
        for (id, p) in prog where p.polished && songs.contains(id) && !excluding.contains(id) {
            guard let last = p.lastPlayed else { continue }
            let interval = pow(2, Double(max(0, p.goodDays - 1)))
            let due = last.addingTimeInterval(interval * 86_400)
            let overdue = now.timeIntervalSince(due)
            if overdue >= 0 && (best == nil || overdue > best!.overdue) { best = (id, overdue) }
        }
        return best?.id
    }

    // MARK: The teacher's note

    /// A short, warm note at the top of the studio, in the buddy's voice.
    public static func teacherNote(buddy: Buddy, name: String?, records: [PlayRecord], homework: Homework,
                                   plan: [PracticeItem], now: Date, calendar: Calendar = .current) -> String {
        // Today plus the six days before it: seven days, not eight.
        let weekAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
        let days = Set(records.filter { $0.date >= weekAgo && $0.isPlaying }.map { calendar.startOfDay(for: $0.date) }).count
        let hwDone = homework.items.filter { isDone($0, records: records, weekStart: homework.weekStart, calendar: calendar) }.count
        let left = plan.filter { !$0.done }.count
        let who = name.map { ", \($0)" } ?? ""
        if left == 0 && !plan.isEmpty {
            return "All done for today\(who)! \(buddy.cheer) That's exactly how real pianists get better: a little, every day."
        }
        if records.isEmpty {
            return "Welcome to your first lesson\(who)! I'm \(buddy.name), your piano teacher. Every day I'll give you a short practice plan. Every week, new homework. Let's start with the first thing on the list."
        }
        if days >= 5 {
            return "\(days) days of practice this week\(who). That's what makes the difference. Homework: \(hwDone) of \(homework.items.count) done. Today's plan is below."
        }
        if days <= 1 {
            return "Good to see you\(who)! Short and often beats long and rare, so let's do today's plan. Even ten minutes counts."
        }
        return "Nice work this week\(who): \(days) practice days so far, and \(hwDone) of \(homework.items.count) homework jobs done. Here's today."
    }
}

// MARK: - Mock exam

/// A practice exam in the RCM style, marked out of 100: repertoire 56,
/// technique 24, ear tests 10, sight reading 10. 60 passes, 70 is honours,
/// 80 first-class honours, 90 with distinction. Only notes and rhythm are
/// marked; a real examiner also listens for dynamics, touch and phrasing.
public enum MockExam {
    public static func id(_ level: ExamLevel) -> String { "exam-\(level.rawValue)" }

    /// The exam's tasks: two pieces and two technique drills at full speed,
    /// a sight-reading piece and the ear tests.
    public static func items(_ level: ExamLevel, records: [PlayRecord], calendar: Calendar = .current) -> [Studio.PracticeItem] {
        let prog = Studio.progress(records, calendar: calendar)
        let byID = Dictionary(LessonLibrary.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let polished = level.repertoire.filter { prog[$0]?.polished == true }
        let pieces = Array((polished + level.repertoire.reversed()).reduce(into: [String]()) { acc, id in
            if !acc.contains(id) { acc.append(id) }
        }.prefix(2))
        var rng = LessonRandom(seed: Studio.seed(level.rawValue))
        let tech = Array(Technique.drills(for: level).shuffled(using: &rng).prefix(2))
        var out: [Studio.PracticeItem] = []
        for id in pieces {
            out.append(.init(kind: .polish, title: byID[id]?.title ?? id, detail: "Repertoire, at full speed.",
                             minutes: 3, action: .play(id, 100), done: false))
        }
        for t in tech {
            out.append(.init(kind: .technique, title: t.title, detail: "Technique, at full speed.",
                             minutes: 1, action: .play(t.id, 100), done: false))
        }
        out.append(.init(kind: .sightReading, title: "Sight reading", detail: "A piece you've never seen.",
                         minutes: 2, action: .learn(SightReading.id(level, day: "exam")), done: false))
        out.append(.init(kind: .earAndTheory, title: "Ear tests", detail: "Clap-back, playback and pitch.",
                         minutes: 3, action: .drill(StudioDrill.id(level, day: "", exam: true)), done: false))
        return out
    }

    public struct Result: Sendable, Equatable {
        public var repertoire: Int
        public var technique: Int
        public var ear: Int
        public var sight: Int
        public var total: Int { repertoire + technique + ear + sight }
        public var passed: Bool { total >= 60 }
        public var grade: String {
            switch total {
            case 90...: "First Class Honours with Distinction"
            case 80..<90: "First Class Honours"
            case 70..<80: "Honours"
            case 60..<70: "Pass"
            default: "Not yet. Keep practising and try again"
            }
        }
    }

    /// Marks from the attempts made since `since` (the start of the exam).
    /// nil until every task has been attempted.
    public static func mark(_ level: ExamLevel, records: [PlayRecord], since: Date,
                            calendar: Calendar = .current) -> Result? {
        let tasks = items(level, records: records.filter { $0.date < since }, calendar: calendar)
        let recent = records.filter { $0.date >= since }
        func score(_ action: Studio.PracticeItem.Action) -> Double? {
            let match: [PlayRecord]
            switch action {
            case .play(let id, _): match = recent.filter { $0.lessonID == id && $0.mode == "play" && ($0.tempoPercent ?? 100) >= 100 }
            case .learn(let id), .drill(let id), .teach(let id): match = recent.filter { $0.lessonID == id }
            default: return nil
            }
            // The first attempt counts, as in a real exam.
            return match.min { $0.date < $1.date }.map { max(0, min(1, $0.accuracy)) }
        }
        var rep: [Double] = [], tech: [Double] = [], ear = 0.0, sight = 0.0
        for t in tasks {
            guard let s = score(t.action) else { return nil }
            switch t.kind {
            case .polish: rep.append(s)
            case .technique: tech.append(s)
            case .earAndTheory: ear = s
            case .sightReading: sight = s
            default: break
            }
        }
        func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
        return Result(repertoire: Int((avg(rep) * 56).rounded()), technique: Int((avg(tech) * 24).rounded()),
                      ear: Int((ear * 10).rounded()), sight: Int((sight * 10).rounded()))
    }

    /// Whether this level's mock exam has been passed (a saved result with
    /// mode "exam" and a score of 60 or more).
    public static func passed(_ level: ExamLevel, records: [PlayRecord]) -> Bool {
        // "placed": a skills check started the kid above this level.
        records.contains { $0.lessonID == id(level) && ($0.mode == "exam" || $0.mode == "placed") && $0.score >= 60 }
    }
}

// MARK: - Finding any lesson

extension LessonLibrary {
    /// A bundled lesson, or one the studio makes (technique, sight reading).
    public static func lesson(_ id: String) -> Lesson? {
        if let l = all.first(where: { $0.id == id }) { return l }
        if id.hasPrefix("tech-") { return Technique.lesson(id: id) }
        if id.hasPrefix("sight-") { return SightReading.lesson(id: id) }
        if id.hasPrefix("drill-") { return StudioDrill.make(id: id)?.lesson }
        if id.hasPrefix(MyPieces.idPrefix) { return MyPieces.shared.lesson(id) }
        if id.hasPrefix("sec:") { return Recital.sectionLesson(id) }
        if id.hasPrefix("fix:") { return FixIt.missionLesson(id) }
        if id.hasPrefix(Duets.prefix) { return Duets.lesson(id) }
        if id.hasPrefix(SkillCoach.idPrefix) { return SkillCoach.lesson(id: id) }
        return nil
    }
}
