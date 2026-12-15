import Foundation

// Note Sketch: write notes on a grand staff with the Apple Pencil.
//
// Coordinates are in staff spaces (the gap between two staff lines), with y
// growing downward and y = 0 on the top line of the treble staff. The grand
// staff here is drawn so the two middle Cs meet: treble lines at y 0...4,
// middle C's ledger line at y 5, bass lines at y 6...10. Every half space is
// one letter name, so a notehead's height alone gives its pitch.

/// The sketch staff's geometry and pitch mapping (C major, no accidentals).
public enum SketchStaff {
    /// Steps are half spaces down from the treble's top line (F5).
    public static let stepRange = -6...24

    /// The step nearest to a height in staff spaces.
    public static func step(atY y: Double) -> Int {
        min(stepRange.upperBound, max(stepRange.lowerBound, Int((y * 2).rounded())))
    }

    public static func y(ofStep step: Int) -> Double { Double(step) / 2 }

    /// Diatonic number: C0 = 0, D0 = 1 ... F5 = 38.
    private static let topLine = 38

    public static func midi(ofStep step: Int) -> Int {
        let d = topLine - step
        let octave = Int((Double(d) / 7).rounded(.down))
        let letter = d - octave * 7
        return 12 * (octave + 1) + [0, 2, 4, 5, 7, 9, 11][letter]
    }

    /// The step of a white key (black keys round down to the white key below).
    public static func step(ofMidi midi: Int) -> Int {
        let octave = midi / 12 - 1
        let letter = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6][((midi % 12) + 12) % 12]
        return topLine - (octave * 7 + letter)
    }

    /// Steps that need a ledger line, for a note at `step`.
    public static func ledgerSteps(for step: Int) -> [Int] {
        if step <= -2 { return stride(from: -2, through: step, by: -2).map { $0 } }
        if step == 10 { return [10] }                       // middle C
        if step >= 22 { return stride(from: 22, through: step, by: 2).map { $0 } }
        return []
    }

    /// Treble notes stem down from the middle line up; bass likewise.
    public static func stemUp(_ step: Int) -> Bool {
        step <= 10 ? step > 4 : step > 16
    }
}

/// One drawn note.
public struct SketchNote: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var step: Int
    public var kind: NoteSketch.Kind
    public var midi: Int { SketchStaff.midi(ofStep: step) }
    public var beats: Double { kind.beats }

    public init(step: Int, kind: NoteSketch.Kind) { self.step = step; self.kind = kind }
}

public enum NoteSketch {
    public struct Point: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }
    public typealias Stroke = [Point]

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case whole, dottedHalf, half, quarter, eighth
        public var beats: Double {
            switch self { case .whole: 4; case .dottedHalf: 3; case .half: 2; case .quarter: 1; case .eighth: 0.5 }
        }
        public var name: String {
            switch self {
            case .whole: "Whole note"; case .dottedHalf: "Dotted half note"; case .half: "Half note"; case .quarter: "Quarter note"; case .eighth: "Eighth note"
            }
        }
        public var shorter: Kind? {
            switch self { case .whole: .dottedHalf; case .dottedHalf: .half; case .half: .quarter; case .quarter: .eighth; case .eighth: nil }
        }
        public var longer: Kind? {
            switch self { case .whole: nil; case .dottedHalf: .whole; case .half: .dottedHalf; case .quarter: .half; case .eighth: .quarter }
        }
    }

    /// What the strokes of one note looked like.
    public struct Reading: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var filled: Bool
        public var stem: Bool
        public var flag: Bool
        public var kind: Kind {
            if !filled { return stem ? .half : .whole }
            return flag ? .eighth : .quarter
        }
        public var step: Int { SketchStaff.step(atY: y) }
    }

    // MARK: Recognising

    private struct Box {
        var minX, maxX, minY, maxY: Double
        var w: Double { maxX - minX }
        var h: Double { maxY - minY }
        var midX: Double { (minX + maxX) / 2 }
        var midY: Double { (minY + maxY) / 2 }
        init(_ pts: [Point]) {
            minX = pts.map(\.x).min() ?? 0; maxX = pts.map(\.x).max() ?? 0
            minY = pts.map(\.y).min() ?? 0; maxY = pts.map(\.y).max() ?? 0
        }
        func distance(to p: Point) -> Double {
            let dx = max(minX - p.x, 0, p.x - maxX), dy = max(minY - p.y, 0, p.y - maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
    }

    private static func length(_ s: Stroke) -> Double {
        zip(s, s.dropFirst()).reduce(0) { t, p in
            let dx = p.1.x - p.0.x, dy = p.1.y - p.0.y
            return t + (dx * dx + dy * dy).squareRoot()
        }
    }

    private static let band = 1.3

    /// Ink in the top and bottom `band` of a tall stroke. A notehead loop
    /// leaves far more ink than a straight stem or a flag's hook.
    private static func endInk(_ s: Stroke, _ b: Box) -> (top: Double, bottom: Double) {
        var top = 0.0, bottom = 0.0
        for (a, c) in zip(s, s.dropFirst()) {
            let d = ((c.x - a.x) * (c.x - a.x) + (c.y - a.y) * (c.y - a.y)).squareRoot()
            if a.y <= b.minY + band && c.y <= b.minY + band { top += d }
            if a.y >= b.maxY - band && c.y >= b.maxY - band { bottom += d }
        }
        return (top, bottom)
    }

    /// Reads the strokes of one note. Nil if there's no notehead.
    public static func recognise(_ strokes: [Stroke]) -> Reading? {
        let strokes = strokes.filter { !$0.isEmpty }
        guard !strokes.isEmpty else { return nil }
        var head: [Stroke] = []
        var stems: [(stroke: Stroke, box: Box)] = []
        var other: [Stroke] = []
        for s in strokes {
            let b = Box(s)
            if b.h >= 2.2 {
                let ink = endInk(s, b)
                if max(ink.top, ink.bottom) >= 2.6 {
                    // A notehead and stem in one stroke: split off the head.
                    let headAtBottom = ink.bottom >= ink.top
                    let h = s.filter { headAtBottom ? $0.y >= b.maxY - band : $0.y <= b.minY + band }
                    let stem = s.filter { headAtBottom ? $0.y < b.maxY - band : $0.y > b.minY + band }
                    head.append(h)
                    if !stem.isEmpty { stems.append((stem, Box(stem))) }
                } else {
                    stems.append((s, b))       // a stem, maybe with a flag hooked on
                }
            } else if max(b.w, b.h) <= 2.2 {
                head.append(s)
            } else {
                other.append(s)
            }
        }
        // Small strokes near a stem's far end are flags, not noteheads.
        var flag = false
        if let stem = stems.first, head.count > 1 {
            let headBox = Box(head.flatMap { $0 })
            let topEnd = Point(x: stem.box.midX, y: stem.box.minY), bottomEnd = Point(x: stem.box.midX, y: stem.box.maxY)
            let headNearTop = headBox.distance(to: topEnd) < headBox.distance(to: bottomEnd)
            let farEnd = headNearTop ? bottomEnd : topEnd
            let flags = head.filter { s in
                let b = Box(s)
                return b.distance(to: farEnd) < 1.0 && abs(b.midY - farEnd.y) < abs(b.midY - (headNearTop ? topEnd.y : bottomEnd.y))
            }
            if !flags.isEmpty, flags.count < head.count {
                flag = true
                head.removeAll { s in flags.contains(s) }
            }
        }
        for s in other where !stems.isEmpty {
            // A longer swoosh off the stem's end.
            let b = Box(s)
            if stems.contains(where: { b.distance(to: Point(x: $0.box.midX, y: $0.box.minY)) < 1.2
                                       || b.distance(to: Point(x: $0.box.midX, y: $0.box.maxY)) < 1.2 }) { flag = true }
        }
        guard !head.isEmpty else { return nil }
        let points = head.flatMap { $0 }
        let box = Box(points)
        guard max(box.w, box.h) <= 2.4 else { return nil }
        // A hook at the far end of a stem stroke is a flag too.
        if let stem = stems.first, !flag { flag = hooked(stem.stroke, headAt: box) }
        // Filled: a dot, or more ink than one loop around the head.
        let ink = head.reduce(0) { $0 + length($1) }
        let loop = Double.pi * (box.w + box.h) / 2
        let filled = max(box.w, box.h) < 0.75 || ink > loop * 1.7
        return Reading(x: box.midX, y: box.midY, filled: filled, stem: !stems.isEmpty, flag: flag && !stems.isEmpty)
    }

    /// Whether a stem stroke bends sideways at the end away from the head.
    private static func hooked(_ stem: Stroke, headAt head: Box) -> Bool {
        let b = Box(stem)
        guard b.h >= 2.2 else { return false }
        let headBelow = head.midY > b.midY
        let tip = stem.filter { headBelow ? $0.y <= b.minY + 1.0 : $0.y >= b.maxY - 1.0 }
        let shaft = stem.filter { headBelow ? $0.y > b.minY + 1.0 : $0.y < b.maxY - 1.0 }
        guard !tip.isEmpty, !shaft.isEmpty else { return false }
        let shaftX = shaft.map(\.x).sorted()[shaft.count / 2]
        return tip.map { abs($0.x - shaftX) }.max()! > 0.6
    }
}

// MARK: - Fix my tune, and harmony

public enum TuneSmith {
    public static let beatsPerBar = 4.0

    /// Tidies a tune so it reads and sounds finished. Returns the new tune and
    /// one plain sentence per change.
    public static func fix(_ tune: [SketchNote]) -> (tune: [SketchNote], changes: [String]) {
        guard !tune.isEmpty else { return (tune, []) }
        var notes = tune
        var changes: [String] = []
        // 1. Giant leaps: bring a note an octave closer to the one before.
        var leaps = 0
        for i in notes.indices.dropFirst() {
            let gap = notes[i].midi - notes[i - 1].midi
            if abs(gap) > 9 {
                let moved = notes[i].step + (gap > 0 ? 7 : -7)
                if SketchStaff.stepRange.contains(moved) { notes[i].step = moved; leaps += 1 }
            }
        }
        if leaps > 0 { changes.append("Brought \(leaps == 1 ? "a big jump" : "\(leaps) big jumps") an octave closer, so it's easier to sing.") }
        // 2. No note may cross a bar line.
        var beat = 0.0, shortened = 0
        for i in notes.indices {
            let room = beatsPerBar - beat.truncatingRemainder(dividingBy: beatsPerBar)
            while notes[i].beats > room + 1e-9, let s = notes[i].kind.shorter { notes[i].kind = s; shortened += 1 }
            beat += notes[i].beats
        }
        if shortened > 0 { changes.append("Shortened \(shortened == 1 ? "a note" : "some notes") that hung over a bar line.") }
        // 3. End on C, the home note, so it sounds finished.
        let last = notes.count - 1
        if notes[last].midi % 12 != 0 {
            let from = notes[last].step
            let candidates = SketchStaff.stepRange.filter { SketchStaff.midi(ofStep: $0) % 12 == 0 }
            notes[last].step = candidates.min { abs($0 - from) < abs($1 - from) } ?? from
            changes.append("Ended on C, the home note, so the tune sounds finished.")
        }
        // 4. Fill the last bar by holding the final note.
        let total = notes.reduce(0) { $0 + $1.beats }
        var gap = (beatsPerBar - total.truncatingRemainder(dividingBy: beatsPerBar)).truncatingRemainder(dividingBy: beatsPerBar)
        if gap > 1e-9 {
            let before = notes[last].beats
            while gap > 1e-9, let longer = notes[last].kind.longer, longer.beats - notes[last].beats <= gap + 1e-9 {
                gap -= longer.beats - notes[last].beats
                notes[last].kind = longer
            }
            if notes[last].beats != before { changes.append("Held the last note longer to fill the final bar.") }
        }
        if changes.isEmpty { changes.append("Your tune already sounds great. Nothing to fix!") }
        return (notes, changes)
    }

    public struct Chord: Sendable, Equatable {
        public var name: String
        public var notes: [Int]
        public var beat: Double
        public var beats: Double
    }

    /// Chords in C major, voiced close together in the left hand.
    private static let palette: [(name: String, pcs: Set<Int>, voicing: [Int])] = [
        ("C", [0, 4, 7], [48, 52, 55]),
        ("G", [7, 11, 2], [47, 50, 55]),
        ("F", [5, 9, 0], [48, 53, 57]),
        ("Am", [9, 0, 4], [45, 48, 52]),
    ]

    /// One left-hand chord per bar, chosen to fit the tune's notes in it.
    public static func harmony(_ tune: [SketchNote]) -> [Chord] {
        let total = tune.reduce(0) { $0 + $1.beats }
        guard total > 0 else { return [] }
        let bars = Int((total / beatsPerBar).rounded(.up))
        var weights = Array(repeating: [Int: Double](), count: bars)
        var beat = 0.0
        for n in tune {
            let bar = min(bars - 1, Int(beat / beatsPerBar))
            let strong = beat.truncatingRemainder(dividingBy: beatsPerBar) < 1e-9 ? 2.0 : 1.0
            weights[bar][n.midi % 12, default: 0] += n.beats * strong
            beat += n.beats
        }
        return (0..<bars).map { bar in
            let w = weights[bar]
            var best = palette[0]
            if bar == bars - 1 {
                best = palette[0]                      // home at the end
            } else {
                var bestScore = -1.0
                for c in palette {
                    let score = c.pcs.reduce(0) { $0 + (w[$1] ?? 0) }
                    if score > bestScore + 1e-9 { bestScore = score; best = c }
                }
            }
            let start = Double(bar) * beatsPerBar
            return Chord(name: best.name, notes: best.voicing, beat: start, beats: min(beatsPerBar, total - start))
        }
    }

    /// The tune (and harmony) as sound: start and length in seconds.
    public static func demo(_ tune: [SketchNote], harmony: [Chord], tempo: Double = 90) -> [DemoNote] {
        let spb = 60 / tempo
        var out: [DemoNote] = []
        var beat = 0.0
        for (i, n) in tune.enumerated() {
            out.append(DemoNote(midi: n.midi, start: beat * spb, duration: n.beats * spb * 0.95, step: i))
            beat += n.beats
        }
        for c in harmony {
            for m in c.notes { out.append(DemoNote(midi: m, start: c.beat * spb, duration: c.beats * spb * 0.95, step: -1)) }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// The tune as a lesson, to save in My Pieces. Bars are tidied first.
    public static func lesson(_ tune: [SketchNote], harmony: [Chord], id: String, title: String, tempo: Double = 90) -> Lesson {
        var notes = tune
        var beat = 0.0
        for i in notes.indices {
            let room = beatsPerBar - beat.truncatingRemainder(dividingBy: beatsPerBar)
            while notes[i].beats > room + 1e-9, let s = notes[i].kind.shorter { notes[i].kind = s }
            beat += notes[i].beats
        }
        var events: [LessonEvent] = []
        beat = 0
        for n in notes {
            events.append(LessonEvent(beat: beat, duration: n.beats, notes: [n.midi], hand: .right))
            beat += n.beats
        }
        let end = (beat / beatsPerBar).rounded(.up) * beatsPerBar
        events += Composer.rests(from: beat, to: end, bpb: beatsPerBar, hand: .right)
        for c in harmony where c.beat < end {
            events.append(LessonEvent(beat: c.beat, duration: min(c.beats, end - c.beat), notes: c.notes, hand: .left))
        }
        if !harmony.isEmpty, let lastChord = harmony.last, lastChord.beat + lastChord.beats < end - 1e-9 {
            events += Composer.rests(from: lastChord.beat + lastChord.beats, to: end, bpb: beatsPerBar, hand: .left)
        }
        events.sort { ($0.beat, $0.hand == .right ? 0 : 1) < ($1.beat, $1.hand == .right ? 0 : 1) }
        return Lesson(id: id, title: title, summary: "A tune I wrote with the Apple Pencil!", order: 0, tempo: tempo,
                      timeSignature: [4, 4], keySignature: 0, hands: harmony.isEmpty ? .right : .both,
                      events: events, kind: .song, concept: nil)
    }
}
