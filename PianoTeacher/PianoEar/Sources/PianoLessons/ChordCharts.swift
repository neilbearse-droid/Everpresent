import Foundation

// The Song Book: kids type the chords of any song they love (from a chord
// website, a friend, or their own ear) and the app turns them into keys to
// play, checks them on the real piano, then lets them jam along with the
// recording. Chord progressions belong to nobody, so any song works.
//
// This file is pure logic: reading chord symbols and choosing voicings.

/// One chord symbol, like "C", "F#m", "Bb7", "Gsus4" or "D/F#".
public struct ChordSymbol: Sendable, Equatable, Hashable {
    public enum Quality: String, Sendable, CaseIterable {
        case major, minor, dominant7, major7, minor7, sus2, sus4, diminished, augmented, power

        /// Semitones above the root, for the notes we play (three at most:
        /// 7th chords drop the 5th, which is how pianists voice them).
        public var intervals: [Int] {
            switch self {
            case .major: [0, 4, 7]
            case .minor: [0, 3, 7]
            case .dominant7: [0, 4, 10]
            case .major7: [0, 4, 11]
            case .minor7: [0, 3, 10]
            case .sus2: [0, 2, 7]
            case .sus4: [0, 5, 7]
            case .diminished: [0, 3, 6]
            case .augmented: [0, 4, 8]
            case .power: [0, 7]
            }
        }

        public var suffix: String {
            switch self {
            case .major: ""
            case .minor: "m"
            case .dominant7: "7"
            case .major7: "maj7"
            case .minor7: "m7"
            case .sus2: "sus2"
            case .sus4: "sus4"
            case .diminished: "dim"
            case .augmented: "aug"
            case .power: "5"
            }
        }
    }

    /// Pitch class of the root, 0 (C) to 11 (B).
    public var root: Int
    public var quality: Quality
    /// Pitch class of a slash bass ("D/F#"), if any.
    public var bass: Int?
    /// Whether the root was written with a flat (so we name it with one).
    public var flat: Bool
    /// True when extra decorations were dropped (e.g. "add9", "13").
    public var simplified: Bool

    public init(root: Int, quality: Quality, bass: Int? = nil, flat: Bool = false, simplified: Bool = false) {
        self.root = ((root % 12) + 12) % 12
        self.quality = quality
        self.bass = bass.map { (($0 % 12) + 12) % 12 }
        self.flat = flat
        self.simplified = simplified
    }

    static let sharpNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    static let flatNames = ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"]

    public static func noteName(_ pc: Int, flat: Bool) -> String {
        (flat ? flatNames : sharpNames)[((pc % 12) + 12) % 12]
    }

    /// How it's written, e.g. "F♯m7" or "D/F♯".
    public var name: String {
        var out = Self.noteName(root, flat: flat) + quality.suffix
        if let bass { out += "/" + Self.noteName(bass, flat: flat) }
        return out
    }

    /// Pitch classes of the notes we play.
    public var pitchClasses: [Int] { quality.intervals.map { (root + $0) % 12 } }

    /// Reads one chord symbol. Returns nil if it isn't one.
    public static func parse(_ raw: String) -> ChordSymbol? {
        var text = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
            .replacingOccurrences(of: "Δ", with: "maj7").replacingOccurrences(of: "°", with: "dim")
            // Half-diminished "ø" is m7b5; "6/9" is a chord, not a slash bass.
            .replacingOccurrences(of: "ø7", with: "m7b5").replacingOccurrences(of: "ø", with: "m7b5")
            .replacingOccurrences(of: "6/9", with: "69")
        guard !text.isEmpty else { return nil }

        // A slash bass: "C/E".
        var bass: Int?
        if let slash = text.firstIndex(of: "/") {
            let after = String(text[text.index(after: slash)...])
            guard let (pc, _, rest) = readNote(after), rest.isEmpty else { return nil }
            bass = pc
            text = String(text[..<slash])
        }
        guard let (root, flat, rest) = readNote(text) else { return nil }
        guard let (quality, simplified) = readQuality(rest) else { return nil }
        return ChordSymbol(root: root, quality: quality, bass: bass, flat: flat, simplified: simplified)
    }

    private static func readNote(_ s: String) -> (Int, Bool, String)? {
        let letters: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        guard let first = s.first, let base = letters[first] else { return nil }
        var rest = s.dropFirst()
        var pc = base
        var flat = false
        if rest.first == "#" { pc += 1; rest = rest.dropFirst() }
        else if rest.first == "b" { pc -= 1; flat = true; rest = rest.dropFirst() }
        return ((pc + 12) % 12, flat, String(rest))
    }

    /// The part after the root. Known suffixes first (longest first), then
    /// tolerant fallbacks: "add9", "6", "9", "13" and friends are simplified
    /// to the nearest chord we voice.
    private static func readQuality(_ s: String) -> (Quality, Bool)? {
        let lower = s
        let exact: [(String, Quality)] = [
            ("", .major), ("maj", .major), ("M", .major),
            ("m", .minor), ("min", .minor), ("-", .minor),
            ("7", .dominant7), ("dom7", .dominant7),
            ("maj7", .major7), ("M7", .major7), ("ma7", .major7),
            ("m7", .minor7), ("min7", .minor7), ("-7", .minor7),
            ("sus2", .sus2), ("sus4", .sus4), ("sus", .sus4), ("7sus4", .sus4),
            ("dim", .diminished),
            ("aug", .augmented), ("+", .augmented),
            ("5", .power),
        ]
        if let hit = exact.first(where: { $0.0 == lower }) { return (hit.1, false) }
        // Decorated chords: keep the core, drop the decoration.
        let fallbacks: [(String, Quality)] = [
            ("maj9", .major7), ("maj13", .major7), ("M9", .major7),
            ("m9", .minor7), ("m11", .minor7), ("min9", .minor7), ("m6", .minor), ("madd9", .minor), ("m(add9)", .minor),
            ("add9", .major), ("add2", .major), ("(add9)", .major), ("6", .major), ("69", .major), ("6/9", .major),
            ("dim7", .diminished), ("m7b5", .diminished),
            ("9", .dominant7), ("11", .dominant7), ("13", .dominant7), ("7b9", .dominant7), ("7#9", .dominant7),
        ]
        if let hit = fallbacks.first(where: { $0.0 == lower }) { return (hit.1, true) }
        return nil
    }

    /// The same chord moved by some semitones.
    public func transposed(_ semitones: Int, preferFlat: Bool? = nil) -> ChordSymbol {
        ChordSymbol(root: root + semitones, quality: quality, bass: bass.map { $0 + semitones },
                    flat: preferFlat ?? flat, simplified: simplified)
    }
}

/// A whole chart, as typed.
public struct ChordChartParse: Sendable, Equatable {
    public var chords: [ChordSymbol]
    /// Words we couldn't read as chords (shown in red so they can be fixed).
    public var unknown: [String]
}

public enum ChordCharts {
    /// Reads a chart: chords separated by spaces, bar lines, commas or new
    /// lines. "x2" repeats the line before it. Section labels like "Verse:"
    /// and "N.C." are skipped.
    public static func parse(_ text: String) -> ChordChartParse {
        var chords: [ChordSymbol] = []
        var unknown: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var lineChords: [ChordSymbol] = []
            for token in line.split(whereSeparator: { " |,\t".contains($0) }) {
                let t = String(token)
                if t.hasSuffix(":") || t.uppercased() == "N.C." || t == "-" || t == "–" { continue }
                let lower = t.lowercased()
                if lower.hasPrefix("x"), let n = Int(lower.dropFirst()), (2...8).contains(n) {
                    let base = lineChords
                    for _ in 1..<n { lineChords += base }
                    continue
                }
                if let c = ChordSymbol.parse(t) { lineChords.append(c) } else { unknown.append(t) }
            }
            chords += lineChords
        }
        return ChordChartParse(chords: chords, unknown: unknown)
    }

    /// Writes chords back as text, e.g. after transposing.
    public static func text(_ chords: [ChordSymbol], perLine: Int = 4) -> String {
        stride(from: 0, to: chords.count, by: perLine).map { start in
            chords[start..<min(chords.count, start + perLine)].map(\.name).joined(separator: " ")
        }
        .joined(separator: "\n")
        .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
    }

    /// Right-hand range: comfortable around middle C, inside the range the
    /// ear hears best.
    public static let rightHand: ClosedRange<Int> = 55...79

    /// Every close-position voicing of a chord (all notes within an octave)
    /// that fits the right-hand range.
    public static func candidates(_ chord: ChordSymbol, in range: ClosedRange<Int> = rightHand) -> [[Int]] {
        let pcs = chord.pitchClasses
        var out: [[Int]] = []
        for bottomPC in pcs {
            for octave in 3...6 {
                let bottom = (octave + 1) * 12 + bottomPC
                // Stack the other notes upward from the bottom note.
                var notes = [bottom]
                for pc in pcs where pc != bottomPC {
                    var n = bottom + ((pc - bottomPC + 12) % 12)
                    if n == bottom { n += 12 }
                    notes.append(n)
                }
                notes.sort()
                if range.contains(notes.first!) && range.contains(notes.last!) && notes.last! - notes.first! < 12 {
                    out.append(notes)
                }
            }
        }
        return Array(Set(out)).sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// Voicings for a whole chart, chosen like a pianist would: start near
    /// middle C, then move as little as possible from chord to chord
    /// (inversions!). Each voicing is sorted low to high.
    public static func voicings(_ chords: [ChordSymbol], in range: ClosedRange<Int> = rightHand) -> [[Int]] {
        var out: [[Int]] = []
        var previous: [Int]?
        for chord in chords {
            let options = candidates(chord, in: range)
            guard !options.isEmpty else { out.append([]); continue }
            let best = options.min { a, b in
                score(a, after: previous) < score(b, after: previous)
            }!
            out.append(best)
            previous = best
        }
        return out
    }

    /// Lower is better: total finger movement from the last chord, plus a
    /// gentle pull back toward the middle so the hand doesn't drift away.
    static func score(_ v: [Int], after previous: [Int]?) -> Double {
        let centre = Double(v.reduce(0, +)) / Double(v.count)
        let drift = abs(centre - 64.5) * 0.35
        guard let previous else { return abs(centre - 64.5) }
        var movement: Double = 0
        for (a, b) in zip(v, previous) { movement += Double(abs(a - b)) }
        let extra: Double = Double(abs(v.count - previous.count)) * 2
        return movement + extra + drift
    }

    /// The left-hand bass note: the slash bass or the root, between C3 and B3.
    public static func bass(_ chord: ChordSymbol) -> Int {
        48 + (chord.bass ?? chord.root)
    }

    /// Ready-made charts to start with: famous progressions and traditional
    /// songs. Kids add their own favourites.
    public static let starters: [StarterChart] = [
        StarterChart(id: "starter-pop-loop", title: "The Pop Loop", detail: "I–V–vi–IV: the loop under so many hits",
                     chords: "C G Am F", tempo: 92),
        StarterChart(id: "starter-sad-loop", title: "The Moody Loop", detail: "vi–IV–I–V: same chords, darker start",
                     chords: "Am F C G", tempo: 84),
        StarterChart(id: "starter-fifties", title: "The 50s Progression", detail: "I–vi–IV–V: doo-wop and ballads",
                     chords: "C Am F G", tempo: 76),
        StarterChart(id: "starter-canon", title: "Canon Chords", detail: "Pachelbel's famous eight",
                     chords: "C G Am Em\nF C F G", tempo: 72),
        StarterChart(id: "starter-royal-road", title: "The Royal Road", detail: "IV–V–iii–vi: a favourite in J-pop and anime songs",
                     chords: "F G Em Am", tempo: 96),
        StarterChart(id: "starter-blues", title: "12-Bar Blues in C", detail: "The road map behind rock and roll",
                     chords: "C7 C7 C7 C7\nF7 F7 C7 C7\nG7 F7 C7 G7", tempo: 104),
        StarterChart(id: "starter-rising-sun", title: "House of the Rising Sun", detail: "Traditional, in A minor",
                     chords: "Am C D F\nAm C E E\nAm C D F\nAm E Am E", tempo: 88),
        StarterChart(id: "starter-greensleeves", title: "Greensleeves", detail: "Traditional English, 1500s",
                     chords: "Am G Am E\nAm G Am E Am\nC G Am E\nC G Am E Am", tempo: 80),
    ]
}

public struct StarterChart: Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var detail: String
    public var chords: String
    public var tempo: Int
}

/// Practising a chart: play each chord, in order, twice through.
public struct ChartRun: Sendable {
    public let chords: [ChordSymbol]
    public let voicings: [[Int]]
    public let passes: Int
    public private(set) var index = 0
    public private(set) var mistakes = 0
    public private(set) var cleanChords = 0
    private var missedThisChord = false

    public init(chords: [ChordSymbol], passes: Int = 2) {
        self.chords = chords
        self.voicings = ChordCharts.voicings(chords)
        self.passes = max(1, passes)
    }

    public var total: Int { chords.count * passes }
    public var isFinished: Bool { index >= total || chords.isEmpty }
    public var current: ChordSymbol? { isFinished ? nil : chords[index % chords.count] }
    public var currentVoicing: [Int] { isFinished ? [] : voicings[index % chords.count] }
    public var next: ChordSymbol? { index + 1 < total ? chords[(index + 1) % chords.count] : nil }
    public var progress: Double { total == 0 ? 1 : Double(index) / Double(total) }

    public mutating func played() {
        guard !isFinished else { return }
        if !missedThisChord { cleanChords += 1 }
        missedThisChord = false
        index += 1
    }

    public mutating func missed() {
        mistakes += 1
        missedThisChord = true
    }

    public var accuracy: Double { total == 0 ? 0 : Double(cleanChords) / Double(total) }
    public var stars: Int { accuracy >= 0.9 ? 3 : (accuracy >= 0.7 ? 2 : 1) }
    /// XP: 2 per chord played, capped so the Song Book tops up lessons.
    public var xp: Int { min(40, 5 + 2 * cleanChords) }
}
