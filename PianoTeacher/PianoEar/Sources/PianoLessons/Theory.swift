import Foundation

// The theory workbook: the written side of piano lessons (the kind of
// homework that goes in a notebook), as short pages of questions at each
// level. Kids answer by tapping choices or by writing notes on a staff.
// Every wrong answer gets a short teacher-style explanation.

public enum Theory {
    public enum Kind: String, Sendable, CaseIterable, Codable {
        case nameNote, writeNote, noteValue, timeSignature, term, symbol, interval, keySignature,
             scale, triad, writeTriad, rhythm

        public var title: String {
            switch self {
            case .nameNote: "Name the note"
            case .writeNote: "Write the note"
            case .noteValue: "Note values"
            case .timeSignature: "Time signatures"
            case .term: "Musical terms"
            case .symbol: "Signs and symbols"
            case .interval: "Intervals"
            case .keySignature: "Key signatures"
            case .scale: "Scales"
            case .triad: "Chords"
            case .writeTriad: "Write a chord"
            case .rhythm: "Complete the bar"
            }
        }
    }

    public enum Answer: Sendable, Equatable {
        case choice(options: [String], correct: Int)
        /// Write notes on the staff (white keys). `anyOctave`: any octave of
        /// the right letter counts.
        case write(clef: Hand, notes: [Int], anyOctave: Bool)
    }

    public struct Question: Sendable, Equatable, Identifiable {
        public var id: String
        public var kind: Kind
        public var prompt: String
        /// Music to show with the question (nil: words only).
        public var music: Lesson?
        /// A big sign to show instead of music (for symbols).
        public var sign: String?
        public var answer: Answer
        /// What the teacher says after a wrong answer.
        public var explanation: String
    }

    // MARK: Pages

    public static let questionsPerPage = 8

    /// A page of questions for `level`. The same page number always gives
    /// the same questions (so a page can be redone and compared).
    public static func page(_ level: ExamLevel, number: Int) -> [Question] {
        var rng = SplitMix(seed: Studio.seed("theory-\(level.rawValue)-\(number)"))
        let kinds = Self.kinds(level)
        var out: [Question] = []
        var used = Set<String>()
        var tries = 0
        while out.count < questionsPerPage && tries < 200 {
            tries += 1
            let kind = kinds[Int(rng.next() % UInt64(kinds.count))]
            let q = make(kind, level: level, rng: &rng, index: out.count, page: number)
            guard used.insert(q.prompt + (q.music.map { "\($0.events.map(\.notes))" } ?? "")).inserted else { continue }
            out.append(q)
        }
        return out
    }

    /// This week's homework page for a level (weeks since a fixed date).
    public static func homeworkPage(_ level: ExamLevel, date: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5))!
        let weeks = calendar.dateComponents([.weekOfYear], from: start, to: date).weekOfYear ?? 0
        return max(1, weeks + 1)
    }

    public static func id(_ level: ExamLevel, page: Int) -> String { "theory:\(level.rawValue):\(page)" }

    /// What each level covers (each level includes the ones before).
    public static func kinds(_ level: ExamLevel) -> [Kind] {
        switch level {
        case .prepA: [.nameNote, .nameNote, .writeNote, .noteValue, .term, .symbol]
        case .prepB: [.nameNote, .writeNote, .noteValue, .timeSignature, .term, .symbol, .rhythm]
        case .level1: [.nameNote, .writeNote, .interval, .interval, .keySignature, .scale, .timeSignature, .rhythm, .term]
        case .level2: [.writeNote, .interval, .keySignature, .scale, .triad, .writeTriad, .rhythm, .term, .symbol]
        case .level3: [.interval, .interval, .keySignature, .scale, .triad, .triad, .writeTriad, .rhythm, .term]
        }
    }

    public static let topics: [ExamLevel: [String]] = [
        .prepA: ["Treble and bass notes", "Note values", "Loud, soft and other terms"],
        .prepB: ["Notes on both staves", "Time signatures 2/4, 3/4, 4/4", "Completing bars", "Signs and terms"],
        .level1: ["Intervals 2nd to octave", "C, G and F major", "Scales", "Rhythm"],
        .level2: ["Major and minor chords", "D and B♭ major, A minor", "Writing chords"],
        .level3: ["Interval qualities", "More keys, major and minor", "Chords in every key"],
    ]

    // MARK: Checking

    /// Is a written answer right? `written` are the notes on the staff.
    public static func check(_ q: Question, written: [Int]) -> Bool {
        guard case .write(_, let notes, let anyOctave) = q.answer else { return false }
        if anyOctave { return written.count == notes.count && Set(written.map { $0 % 12 }) == Set(notes.map { $0 % 12 }) }
        // A triad written an octave higher or lower is still the same triad.
        if notes.count == 3, written.count == 3 {
            let w = written.sorted(), n = notes.sorted()
            let shift = w[0] - n[0]
            if shift % 12 == 0, zip(w, n).allSatisfy({ $0 - $1 == shift }) { return true }
        }
        return Set(written) == Set(notes) && written.count == notes.count
    }

    public static func check(_ q: Question, choice: Int) -> Bool {
        guard case .choice(_, let correct) = q.answer else { return false }
        return choice == correct
    }

    /// Stars for a page: 8/8 three, 6+ two, 4+ one.
    public static func stars(right: Int, of total: Int) -> Int {
        let a = Double(right) / Double(max(1, total))
        return a >= 0.99 ? 3 : a >= 0.75 ? 2 : a >= 0.5 ? 1 : 0
    }

    // MARK: Making questions

    static let letters = ["C", "D", "E", "F", "G", "A", "B"]
    static let whiteOffsets = [0, 2, 4, 5, 7, 9, 11]

    static func letter(_ midi: Int) -> String { letters[whiteOffsets.firstIndex(of: ((midi % 12) + 12) % 12) ?? 0] }

    /// White keys on or near each staff (one ledger line each way).
    static func whiteKeys(_ clef: Hand) -> [Int] {
        let range = clef == .left ? 40...62 : 60...81
        return range.filter { whiteOffsets.contains($0 % 12) }
    }

    static func show(_ notes: [[Int]], clef: Hand, beats: Double = 4, key: Int = 0, time: [Int] = [4, 4]) -> Lesson {
        var events: [LessonEvent] = []
        var b = 0.0
        for chord in notes {
            events.append(LessonEvent(beat: b, duration: beats, notes: chord, hand: clef))
            b += beats
        }
        let bar = Double(time[0]) * 4 / Double(time[1])
        let total = max(bar, (b / bar).rounded(.up) * bar)
        // Fill the bar with rests the staff can draw (no 3½-beat rest).
        while total - b > 1e-9 {
            let left = total - b
            let barEnd = ((b / bar).rounded(.down) + 1) * bar
            let room = min(left, barEnd - b)
            let sizes: [Double] = [4, 2, 1, 0.5, 0.25]
            let d = sizes.first { (size: Double) -> Bool in
                let fits = size <= room + 1e-9
                let onGrid = (b / size).rounded() * size == b
                return fits && onGrid
            } ?? room
            events.append(LessonEvent(beat: b, duration: d, notes: [], hand: clef))
            b += d
        }
        return Lesson(id: "theory-show", title: "Question", summary: "", order: 0, tempo: 80, timeSignature: time,
                      keySignature: key, hands: clef, events: events, kind: .practice, concept: nil)
    }

    /// "an" before note names that start with a vowel sound (A, E, F).
    static func article(_ name: String) -> String { ["A", "E", "F"].contains(String(name.prefix(1))) ? "an" : "a" }

    static func shuffledChoices(_ right: String, wrong: [String], rng: inout SplitMix) -> Answer {
        var options = Array(Array(Set(wrong.filter { $0 != right })).sorted().shuffledStable(&rng).prefix(3))
        options.append(right)
        options = options.shuffledStable(&rng)
        return .choice(options: options, correct: options.firstIndex(of: right)!)
    }

    static func make(_ kind: Kind, level: ExamLevel, rng: inout SplitMix, index: Int, page: Int) -> Question {
        let id = "theory-\(level.rawValue)-\(page)-\(index)"
        func pick<T>(_ a: [T]) -> T { a[Int(rng.next() % UInt64(a.count))] }
        switch kind {
        case .nameNote:
            let clef: Hand = level == .prepA && rng.next() % 3 != 0 ? .right : pick([Hand.right, .left])
            let m = pick(whiteKeys(clef))
            let right = letter(m)
            return Question(id: id, kind: kind, prompt: "What is the name of this note?", music: show([[m]], clef: clef),
                            answer: .choice(options: letters, correct: letters.firstIndex(of: right)!),
                            explanation: clef == .right
                                ? "In the treble clef the lines are E G B D F (Every Good Boy Deserves Fun) and the spaces spell FACE. This one is \(right)."
                                : "In the bass clef the lines are G B D F A (Good Boys Do Fine Always) and the spaces are A C E G (All Cows Eat Grass). This one is \(right).")
        case .writeNote:
            let clef = pick([Hand.right, .left])
            let m = pick(whiteKeys(clef).filter { clef == .right ? $0 >= 62 && $0 <= 79 : $0 >= 43 && $0 <= 57 })
            let name = letter(m)
            return Question(id: id, kind: kind, prompt: "Write \(article(name)) \(name) on the \(clef == .right ? "treble" : "bass") staff.",
                            music: nil, answer: .write(clef: clef, notes: [m], anyOctave: true),
                            explanation: "Count up from a note you know. In the \(clef == .right ? "treble clef, the clef curls around the G line" : "bass clef, the two dots sit either side of the F line"). Any \(name) on the staff is right.")
        case .noteValue:
            let values: [(String, Double, String)] = [("whole note", 4, "𝅝"), ("half note", 2, "𝅗𝅥"), ("quarter note", 1, "♩"),
                                                      ("eighth note", 0.5, "♪"), ("dotted half note", 3, "𝅗𝅥.")]
            let v = pick(level == .prepA ? Array(values.prefix(3)) : values)
            let beats = v.1 == 0.5 ? "½" : String(Int(v.1))
            let note: Int = 67
            return Question(id: id, kind: kind, prompt: "How many beats does a \(v.0) get in 4/4 time?",
                            music: show([[note]], clef: .right, beats: v.1), sign: nil,
                            answer: shuffledChoices(beats, wrong: ["½", "1", "2", "3", "4"], rng: &rng),
                            explanation: "Whole = 4 beats, half = 2, quarter = 1, eighth = ½. A dot adds half the note's value again, so a dotted half is 2 + 1 = 3.")
        case .timeSignature:
            let t = pick([[2, 4], [3, 4], [4, 4]] + (level >= .level1 ? [[6, 8]] : []))
            if t == [6, 8] {
                return Question(id: id, kind: kind, prompt: "In 6/8 time, how many eighth notes fit in one bar?", music: nil,
                                answer: shuffledChoices("6", wrong: ["3", "8", "4", "2"], rng: &rng),
                                explanation: "The top number counts the beats (6) and the bottom says which note gets one beat (8 = eighth notes).")
            }
            return Question(id: id, kind: kind, prompt: "How many quarter-note beats are in each bar of \(t[0])/\(t[1]) time?", music: nil,
                            answer: shuffledChoices(String(t[0]), wrong: ["2", "3", "4", "6"], rng: &rng),
                            explanation: "The top number tells how many beats in a bar. The bottom 4 means a quarter note gets one beat.")
        case .term:
            let all: [(String, String, ExamLevel)] = [
                ("forte (f)", "loud", .prepA), ("piano (p)", "soft", .prepA), ("crescendo", "becoming louder", .prepA),
                ("diminuendo", "becoming softer", .prepB), ("legato", "smooth and connected", .prepB), ("staccato", "short and detached", .prepB),
                ("mezzo forte (mf)", "medium loud", .prepB), ("ritardando", "slowing down gradually", .level1),
                ("andante", "at a walking pace", .level1), ("allegro", "fast and lively", .level1), ("adagio", "slowly", .level2),
                ("a tempo", "return to the normal speed", .level2), ("fermata", "hold the note longer than its value", .level1),
                ("dolce", "sweetly", .level2), ("D.C. al Fine", "go back to the start and play to Fine", .level2),
                ("moderato", "at a moderate speed", .level3), ("cantabile", "in a singing style", .level3), ("accent", "play this note louder", .level3),
            ]
            let pool = all.filter { $0.2 <= level }
            let t = pick(pool)
            return Question(id: id, kind: kind, prompt: "What does \(t.0) mean?", music: nil,
                            answer: shuffledChoices(t.1, wrong: pool.map(\.1).shuffledStable(&rng), rng: &rng),
                            explanation: "\(t.0.prefix(1).uppercased() + t.0.dropFirst()) means \(t.1). Most musical words are Italian.")
        case .symbol:
            let signs: [(String, String, String)] = [
                ("𝄞", "treble clef", "It curls around the G line, so it's also called the G clef."),
                ("𝄢", "bass clef", "Its two dots sit either side of the F line, so it's also called the F clef."),
                ("♯", "sharp", "A sharp raises a note by a half step: the very next key to the right."),
                ("♭", "flat", "A flat lowers a note by a half step: the very next key to the left."),
                ("♮", "natural", "A natural cancels a sharp or flat."),
                ("𝄐", "fermata", "A fermata means hold the note a little longer than usual."),
                ("𝄇", "repeat sign", "The two dots mean go back and play that part again."),
                ("𝄀", "bar line", "Bar lines divide the music into bars (measures)."),
            ]
            let s = pick(signs)
            return Question(id: id, kind: kind, prompt: "What is this sign called?", music: nil, sign: s.0,
                            answer: shuffledChoices(s.1, wrong: signs.map(\.1).shuffledStable(&rng), rng: &rng),
                            explanation: s.2)
        case .interval:
            let numbers = ["unison", "2nd", "3rd", "4th", "5th", "6th", "7th", "octave"]
            let clef = pick([Hand.right, .left])
            let keys = whiteKeys(clef)
            let lowIndex = Int(rng.next() % UInt64(max(1, keys.count - 8)))
            let span = 1 + Int(rng.next() % (level >= .level2 ? 7 : 4))
            let a = keys[lowIndex], b = keys[min(keys.count - 1, lowIndex + span)]
            let size = min(span, keys.firstIndex(of: b)! - lowIndex)
            let harmonic = rng.next() % 2 == 0
            if level == .level3 && [2, 4, 7].contains(size) {
                // Quality: major or minor 3rd, perfect 5th or octave.
                let semis = b - a
                let quality = size == 2 ? (semis == 4 ? "major 3rd" : "minor 3rd") : size == 4 ? (semis == 7 ? "perfect 5th" : "diminished 5th") : "perfect octave"
                return Question(id: id, kind: kind, prompt: "Name this interval exactly.", music: show(harmonic ? [[a, b]] : [[a], [b]], clef: clef, beats: harmonic ? 4 : 2),
                                answer: shuffledChoices(quality, wrong: ["major 3rd", "minor 3rd", "perfect 5th", "perfect 4th", "perfect octave"], rng: &rng),
                                explanation: "Count the half steps: a major 3rd is 4, a minor 3rd is 3, a perfect 5th is 7, an octave is 12.")
            }
            let right = numbers[size]
            return Question(id: id, kind: kind, prompt: "What interval is this?", music: show(harmonic ? [[a, b]] : [[a], [b]], clef: clef, beats: harmonic ? 4 : 2),
                            answer: shuffledChoices(right, wrong: Array(numbers[1...]), rng: &rng),
                            explanation: "Count the letter names from the bottom note to the top, counting both: \(letter(a)) to \(letter(b)) is a \(right). Line to line is an odd number (3rd, 5th, 7th); line to space is even.")
        case .keySignature:
            let keys: [(String, Int, ExamLevel)] = [("C major", 0, .level1), ("G major", 1, .level1), ("F major", -1, .level1),
                                                     ("D major", 2, .level2), ("B♭ major", -2, .level2), ("A major", 3, .level3), ("E♭ major", -3, .level3)]
            let pool = keys.filter { $0.2 <= level }
            let k = pick(pool)
            let describe = k.1 == 0 ? "no sharps or flats" : k.1 > 0 ? "\(k.1) sharp\(k.1 == 1 ? "" : "s")" : "\(-k.1) flat\(k.1 == -1 ? "" : "s")"
            let sharps = ["F♯", "C♯", "G♯"], flats = ["B♭", "E♭", "A♭"]
            let which = k.1 > 0 ? sharps.prefix(k.1).joined(separator: ", ") : flats.prefix(-k.1).joined(separator: ", ")
            return Question(id: id, kind: kind, prompt: "Which major key has this key signature?",
                            music: show([[]], clef: .right, key: k.1),
                            answer: shuffledChoices(k.1 == 0 ? "C major" : k.0, wrong: pool.map(\.0), rng: &rng),
                            explanation: k.1 == 0 ? "No sharps or flats: C major." : "\(k.0) has \(describe)\(which.isEmpty ? "" : ": \(which)"). Sharps go in the order F C G D A E B; flats B E A D G C F.")
        case .scale:
            let scales: [(String, String, String, ExamLevel)] = [
                ("G major", "F♯", "G A B C D E F♯ G", .level1), ("F major", "B♭", "F G A B♭ C D E F", .level1),
                ("D major", "F♯ and C♯", "D E F♯ G A B C♯ D", .level2), ("B♭ major", "B♭ and E♭", "B♭ C D E♭ F G A B♭", .level2),
                ("A major", "F♯, C♯ and G♯", "A B C♯ D E F♯ G♯ A", .level3),
            ]
            let s = pick(scales.filter { $0.3 <= level })
            return Question(id: id, kind: kind, prompt: "Which notes need sharps or flats in the \(s.0) scale?", music: nil,
                            answer: shuffledChoices(s.1, wrong: scales.map(\.1) + ["None", "C♯", "E♭"], rng: &rng),
                            explanation: "Every major scale goes whole, whole, half, whole, whole, whole, half. For \(s.0) that gives \(s.2).")
        case .triad:
            let roots = level >= .level3 ? [60, 62, 64, 65, 67, 69] : [60, 62, 65, 67, 69]
            let root = pick(roots)
            let minorRoots: Set<Int> = [62, 64, 69]
            let isMinor = minorRoots.contains(root)
            let third = root + (isMinor ? 3 : 4)
            let name = "\(letter(root)) \(isMinor ? "minor" : "major")"
            let others = roots.filter { $0 != root }.map { "\(letter($0)) \(minorRoots.contains($0) ? "minor" : "major")" } + ["\(letter(root)) \(isMinor ? "major" : "minor")"]
            return Question(id: id, kind: kind, prompt: "Name this chord.", music: show([[root, third, root + 7]], clef: .right),
                            answer: shuffledChoices(name, wrong: others, rng: &rng),
                            explanation: "The bottom note of a root-position triad names it (\(letter(root))). A major chord has 4 half steps to the middle note; minor has 3. This one has \(isMinor ? 3 : 4), so it's \(name).")
        case .writeTriad:
            let roots = [60, 65, 67, 62, 69]
            let root = pick(level >= .level3 ? roots : Array(roots.prefix(3)))
            let white = (55...96).filter { whiteOffsets.contains($0 % 12) }
            let i = white.firstIndex(of: root)!
            let notes = [white[i], white[i + 2], white[i + 4]]
            return Question(id: id, kind: kind, prompt: "Write \(article(letter(root))) \(letter(root)) triad: three notes stacked line-line-line or space-space-space.",
                            music: nil, answer: .write(clef: .right, notes: notes, anyOctave: false),
                            explanation: "Start on \(letter(root)), skip a letter, then skip again: \(notes.map(letter).joined(separator: " – ")). On the staff they sit all on lines or all in spaces, like a snowman.")
        case .rhythm:
            let bars: [(String, [Double], String)] = [
                ("4/4", [2, 1], "quarter note"), ("4/4", [1, 1, 1], "quarter note"), ("4/4", [2], "half note"),
                ("3/4", [1, 1], "quarter note"), ("3/4", [1], "half note"), ("2/4", [1], "quarter note"),
                ("4/4", [1, 2], "quarter note"), ("4/4", [3], "quarter note"), ("3/4", [2], "quarter note"), ("4/4", [], "whole note"),
            ] + (level >= .level1 ? [("4/4", [1, 1], "half note"), ("3/4", [], "dotted half note"), ("4/4", [1], "dotted half note")] : [])
            let b = pick(bars)
            let parts = b.0.split(separator: "/").compactMap { Int($0) }
            var events: [LessonEvent] = []
            var t = 0.0
            for (k, d) in b.1.enumerated() {
                events.append(LessonEvent(beat: t, duration: d, notes: [[72, 71, 69][k % 3]], hand: .right))
                t += d
            }
            let barBeats = Double(parts[0])
            events.append(LessonEvent(beat: t, duration: barBeats - t, notes: [], hand: .right))
            let lesson = Lesson(id: "theory-show", title: "Question", summary: "", order: 0, tempo: 80, timeSignature: parts, keySignature: 0,
                                hands: .right, events: events, kind: .practice, concept: nil)
            let missing = barBeats - t
            return Question(id: id, kind: kind, prompt: "The rest at the end of this \(b.0) bar could be one note instead. Which note would fill it?",
                            music: lesson,
                            answer: shuffledChoices(b.2, wrong: ["quarter note", "half note", "whole note", "dotted half note", "eighth note"], rng: &rng),
                            explanation: "Add up the beats already there: \(b.1.isEmpty ? "none" : b.1.map { String(Int($0)) }.joined(separator: " + ")). A \(b.0) bar needs \(Int(barBeats)), so \(missing == 1 ? "1 beat is" : "\(Int(missing)) beats are") missing: that's a \(b.2).")
        }
    }

}

/// A small, seedable random number generator (same pages every time).
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension Array {
    func shuffledStable(_ rng: inout SplitMix) -> [Element] {
        var a = self
        guard a.count > 1 else { return a }
        for i in stride(from: a.count - 1, to: 0, by: -1) {
            let j = Int(rng.next() % UInt64(i + 1))
            a.swapAt(i, j)
        }
        return a
    }
}
