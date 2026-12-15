import Foundation

// SheetScore: what a sheet-music reader (Claude, or the reader on the iPad)
// hands back after reading a photo. It mirrors the page: bars, and in each
// bar the right hand's and left hand's notes in order. The fix-up screen
// edits this, and `lesson()` turns it into a lesson the ear can check.

public struct SheetScore: Codable, Sendable, Equatable {
    public var title: String
    /// Beats per minute (a guess from the tempo word if there's no number).
    public var tempo: Double
    /// e.g. [3, 4].
    public var timeSignature: [Int]
    /// Sharps are positive, flats negative.
    public var keySignature: Int
    public var measures: [Measure]

    /// True when at least one bar holds a real note (not just rests).
    public var hasNotes: Bool {
        measures.contains { m in (m.right + m.left).contains { !$0.midi.isEmpty } }
    }

    public init(title: String, tempo: Double, timeSignature: [Int], keySignature: Int, measures: [Measure]) {
        self.title = title
        self.tempo = tempo
        self.timeSignature = timeSignature
        self.keySignature = keySignature
        self.measures = measures
    }

    public struct Measure: Codable, Sendable, Equatable {
        /// Treble staff (right hand).
        public var right: [Item]
        /// Bass staff (left hand).
        public var left: [Item]
        public init(right: [Item] = [], left: [Item] = []) {
            self.right = right
            self.left = left
        }
        public subscript(hand: Hand) -> [Item] {
            get { hand == .left ? left : right }
            set { if hand == .left { left = newValue } else { right = newValue } }
        }
    }

    /// A note, a chord, or a rest (no notes).
    public struct Item: Codable, Sendable, Equatable {
        /// Sounding pitches like "C4", "F#4", "Bb3" (key signature and
        /// accidentals already applied). Empty for a rest.
        public var notes: [String]
        public var duration: Length
        public var dotted: Bool
        /// Finger numbers, one per note, or empty.
        public var fingers: [Int]

        public init(notes: [String], duration: Length, dotted: Bool = false, fingers: [Int] = []) {
            self.notes = notes
            self.duration = duration
            self.dotted = dotted
            self.fingers = fingers
        }

        public var isRest: Bool { notes.isEmpty }
        public var beats: Double { duration.beats * (dotted ? 1.5 : 1) }
        public var midi: [Int] { notes.compactMap(SheetScore.midi) }
    }

    public enum Length: String, Codable, Sendable, CaseIterable {
        case whole, half, quarter, eighth, sixteenth
        public var beats: Double {
            switch self {
            case .whole: 4
            case .half: 2
            case .quarter: 1
            case .eighth: 0.5
            case .sixteenth: 0.25
            }
        }
        /// One step shorter / longer (for the fix-up screen).
        public var shorter: Length? { Length.allCases.firstIndex(of: self).flatMap { $0 + 1 < Length.allCases.count ? Length.allCases[$0 + 1] : nil } }
        public var longer: Length? { Length.allCases.firstIndex(of: self).flatMap { $0 > 0 ? Length.allCases[$0 - 1] : nil } }
    }

    /// The meter the lesson will actually use: anything the staff can't show
    /// (a Claude answer of 9/16 or 13/8) falls back to 4/4, and the bar
    /// length must agree with it or notes land across the bar lines.
    public var safeTimeSignature: [Int] {
        timeSignature.count == 2 && (1...12).contains(timeSignature[0]) && [2, 4, 8].contains(timeSignature[1])
            ? timeSignature : [4, 4]
    }

    public var barBeats: Double {
        let ts = safeTimeSignature
        return Double(ts[0]) * 4 / Double(ts[1])
    }

    // MARK: Pitch names

    /// "C4" is middle C (60). Accepts #, b, x/## and bb, and ♯/♭.
    public static func midi(_ name: String) -> Int? {
        var s = name.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
            .replacingOccurrences(of: "♮", with: "")
        guard let first = s.first?.uppercased(), let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][first] else { return nil }
        s.removeFirst()
        var shift = 0
        while let c = s.first, c == "#" || c == "b" || c == "x" || c == "n" {
            shift += c == "#" ? 1 : (c == "x" ? 2 : (c == "b" ? -1 : 0))
            s.removeFirst()
        }
        guard let octave = Int(s), (-1...9).contains(octave) else { return nil }
        return (octave + 1) * 12 + base + shift
    }

    /// A name for a MIDI note, spelled with flats in flat keys.
    public static func name(_ midi: Int, flats: Bool) -> String {
        let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
        let pc = ((midi % 12) + 12) % 12
        return (flats ? flatNames : sharpNames)[pc] + "\(midi / 12 - 1)"
    }

    // MARK: To a lesson

    /// Where a lesson event came from, so a tap on the score can edit it.
    public struct Ref: Sendable, Hashable {
        public var measure: Int
        public var hand: Hand
        public var index: Int
    }

    public struct Built: Sendable {
        public var lesson: Lesson
        /// Lesson event index -> the item it came from.
        public var refs: [Int: Ref]
        /// Plain-language notes on what was changed to make it fit.
        public var notes: [String]
    }

    /// Builds a lesson. Bars that are too long are cut, short bars are
    /// padded with rests, and a short first bar is treated as a pickup.
    public func lesson(id: String) -> Built {
        let bar = barBeats
        var remarks: [String] = []
        var events: [LessonEvent] = []
        var sources: [String: Ref] = [:]
        // A pickup: the first bar is short in every hand that plays in it.
        let firstLengths = Hand.allCases.filter { $0 != .both }.compactMap { h -> Double? in
            guard let m = measures.first, !m[h].isEmpty else { return nil }
            return m[h].reduce(0) { $0 + $1.beats }
        }
        let pickup = (firstLengths.max() ?? bar) < bar - 1e-9 && measures.count > 1
        var cut = 0, dropped = 0
        for hand in [Hand.right, .left] {
            var line: [LessonEvent] = []
            for (m, measure) in measures.enumerated() {
                let items = measure[hand]
                let used = items.reduce(0) { $0 + $1.beats }
                var t = Double(m) * bar + (m == 0 && pickup ? bar - used : 0)
                let end = Double(m + 1) * bar
                for (i, item) in items.enumerated() {
                    guard t < end - 1e-9 else { cut += 1; break }
                    let length = min(item.beats, end - t)
                    let pitches = Array(Set(item.midi.filter { (36...96).contains($0) })).sorted()
                    dropped += item.midi.count - pitches.count
                    if !pitches.isEmpty {
                        let fingers = item.fingers.count == item.notes.count && pitches.count == item.notes.count
                            ? zip(item.midi, item.fingers).sorted { $0.0 < $1.0 }.map(\.1).filter { (1...5).contains($0) } : []
                        line.append(LessonEvent(beat: t, duration: length, notes: pitches, hand: hand,
                                                fingers: fingers.count == pitches.count ? fingers : nil))
                        sources["\(hand.rawValue)@\(t)"] = Ref(measure: m, hand: hand, index: i)
                    }
                    t += length
                }
            }
            guard !line.isEmpty else { continue }
            events += MusicXMLImport.fillBars(line, hand: hand, barBeats: bar, end: Double(measures.count) * bar)
        }
        if cut > 0 { remarks.append("\(cut) note\(cut == 1 ? "" : "s") didn't fit in \(cut == 1 ? "its bar" : "their bars") and \(cut == 1 ? "was" : "were") left out.") }
        if dropped > 0 { remarks.append("\(dropped) very high or very low note\(dropped == 1 ? " was" : "s were") left out.") }
        if pickup { remarks.append("The first bar is a pickup (it starts part-way through the bar).") }
        if events.isEmpty {
            events = [LessonEvent(beat: 0, duration: min(4, bar), notes: [], hand: .right)]
        }
        events.sort { ($0.beat, $0.hand.rawValue) < ($1.beat, $1.hand.rawValue) }
        var refs: [Int: Ref] = [:]
        for (i, e) in events.enumerated() where !e.isRest {
            if let r = sources["\(e.hand.rawValue)@\(e.beat)"] { refs[i] = r }
        }
        let played = Set(events.filter { !$0.isRest }.map(\.hand))
        let ts = timeSignature.count == 2 && (1...12).contains(timeSignature[0]) && [2, 4, 8].contains(timeSignature[1])
            ? timeSignature : [4, 4]
        let lesson = Lesson(id: id, title: title.isEmpty ? "My piece" : title, summary: "Read from a photo",
                            order: 10_000, tempo: min(160, max(40, tempo.rounded())), timeSignature: ts,
                            keySignature: max(-7, min(7, keySignature)),
                            hands: played.count > 1 ? .both : (played.first ?? .right),
                            events: events, kind: .song, concept: nil)
        return Built(lesson: lesson, refs: refs, notes: remarks)
    }
}
