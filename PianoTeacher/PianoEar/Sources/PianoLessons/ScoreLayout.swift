import Foundation
import PianoEar

/// Where everything in a lesson goes on a grand staff.
///
/// Units: x in staff spaces from the left edge; vertical positions are
/// diatonic steps (C4 = 28, each line or space is one step). The app turns
/// these into points. Kept free of SwiftUI so it can be tested anywhere.
///
/// v1 vocabulary: treble and bass clefs, whole to eighth notes and rests,
/// dots, sharps, flats, naturals, key and time signatures, ledger lines,
/// bar lines and finger numbers. Eighths get flags (no beams yet); chords
/// with seconds overlap their heads (not used in early lessons).
public struct ScoreLayout: Sendable {
    public enum Staff: Sendable { case treble, bass }

    public enum Accidental: Sendable, Equatable { case sharp, flat, natural }

    public enum HeadKind: Sendable { case whole, half, filled }

    public enum RestKind: Sendable { case whole, half, quarter, eighth, sixteenth }

    public struct Head: Sendable {
        public var midi: Int
        public var staff: Staff
        public var step: Int
        public var x: Double
        public var kind: HeadKind
        public var accidental: Accidental?
        public var dotted: Bool
        /// Ledger line steps needed for this head.
        public var ledgers: [Int]
        public var eventIndex: Int
        /// Sideways shift of the notehead in staff spaces: in a chord with a
        /// second, one of the two heads sits on the other side of the stem.
        public var xOffset: Double = 0
        /// Accidentals in a chord stack leftwards in columns; 0 is nearest.
        public var accidentalColumn: Int = 0
    }

    public struct Stem: Sendable {
        public var staff: Staff
        public var x: Double
        /// From the note end of the stem to its free end, in steps.
        public var fromStep: Double
        public var toStep: Double
        public var up: Bool
        public var flags: Int
        public var eventIndex: Int
    }

    public struct Rest: Sendable {
        public var staff: Staff
        public var x: Double
        public var kind: RestKind
        /// Step of the glyph's reference point (SMuFL origin).
        public var step: Int
        public var dotted: Bool
        public var eventIndex: Int
    }

    public struct Finger: Sendable {
        public var staff: Staff
        public var x: Double
        public var step: Double
        public var number: Int
        public var eventIndex: Int
        /// 0 = nearest the staff (chords stack their fingers).
        public var row: Int = 0
    }

    /// A dynamic marking ("p", "mf", "cresc."), drawn between the staves.
    public struct DynamicMark: Sendable, Equatable {
        public var x: Double
        public var text: String
    }

    public struct KeySignatureMark: Sendable {
        public var staff: Staff
        public var x: Double
        public var step: Int
        public var accidental: Accidental
    }

    public private(set) var heads: [Head] = []
    public private(set) var stems: [Stem] = []
    public private(set) var rests: [Rest] = []
    public private(set) var fingers: [Finger] = []
    public private(set) var dynamics: [DynamicMark] = []
    public private(set) var barlines: [Double] = []
    public private(set) var finalBarline: Double = 0
    public private(set) var keySignature: [KeySignatureMark] = []
    public private(set) var timeSignature: (top: Int, bottom: Int, x: Double)
    /// Clefs, key and time signature sit left of this; notes scroll to its right.
    public private(set) var headerWidth: Double = 0
    public private(set) var width: Double = 0
    /// Staff spaces needed above the treble staff's top line and below the
    /// bass staff's bottom line (at least 4 and 5).
    public private(set) var spaceAbove: Double = 4
    public private(set) var spaceBelow: Double = 5
    /// Total height in staff spaces: margins, two staves and the 5-space gap.
    public var height: Double { spaceAbove + 4 + 5 + 4 + spaceBelow }
    /// Onset beats and their x, in order, ending at the final bar line.
    /// Play mode scrolls by interpolating between these.
    public private(set) var beatMarks: [(beat: Double, x: Double)] = []

    /// x at any beat, so a note's head crosses the hit line exactly on its
    /// beat. Before the first note (the count-in) it keeps the first gap's
    /// speed; after the end, the last one's.
    public func x(atBeat beat: Double) -> Double {
        guard let first = beatMarks.first else { return headerWidth }
        guard beatMarks.count > 1 else { return first.x }
        var i = beatMarks.firstIndex { $0.beat > beat } ?? beatMarks.count - 1
        i = min(max(i, 1), beatMarks.count - 1)
        let a = beatMarks[i - 1], b = beatMarks[i]
        guard b.beat > a.beat else { return a.x }
        return a.x + (beat - a.beat) / (b.beat - a.beat) * (b.x - a.x)
    }

    /// x of each event (by index into `Lesson.events`).
    public private(set) var eventX: [Int: Double] = [:]

    // Staff geometry in steps.
    public static let trebleBottom = 30   // E4
    public static let bassBottom = 18     // G2
    public static func bottomStep(_ staff: Staff) -> Int { staff == .treble ? trebleBottom : bassBottom }
    public static func middleStep(_ staff: Staff) -> Int { bottomStep(staff) + 4 }

    public init(lesson: Lesson) {
        timeSignature = (lesson.timeSignature.first ?? 4, lesson.timeSignature.last ?? 4, 0)
        layOut(lesson)
    }

    // MARK: - Spelling

    /// Letter (C = 0 ... B = 6), octave and alteration (-1, 0, +1) for a key,
    /// sharps or flats depending on the key signature.
    public static func spell(_ midi: Int, preferFlats: Bool, key: Int = 0) -> (letter: Int, octave: Int, alter: Int) {
        let pc = ((midi % 12) + 12) % 12
        // Keys with six or seven accidentals spell some white keys with the
        // key's own letter: C♭ and F♭ in flat keys, E♯ and B♯ in sharp keys.
        if key <= -6 && pc == 11 { return (0, midi / 12, -1) }                 // C♭ (sounds as B)
        if key <= -7 && pc == 4 { return (3, midi / 12 - 1, -1) }              // F♭ (sounds as E)
        if key >= 6 && pc == 5 { return (2, midi / 12 - 1, 1) }                // E♯ (sounds as F)
        if key >= 7 && pc == 0 { return (6, midi / 12 - 2, 1) }                // B♯ (sounds as C)
        let sharp: [(Int, Int)] = [(0, 0), (0, 1), (1, 0), (1, 1), (2, 0), (3, 0), (3, 1), (4, 0), (4, 1), (5, 0), (5, 1), (6, 0)]
        let flat: [(Int, Int)] = [(0, 0), (1, -1), (1, 0), (2, -1), (2, 0), (3, 0), (4, -1), (4, 0), (5, -1), (5, 0), (6, -1), (6, 0)]
        let (letter, alter) = (preferFlats ? flat : sharp)[pc]
        return (letter, midi / 12 - 1, alter)
    }

    /// Letters altered by a key signature: positive = sharps, negative = flats.
    public static func keyAlterations(_ fifths: Int) -> [Int: Int] {
        let sharpOrder = [3, 0, 4, 1, 5, 2, 6]   // F C G D A E B
        let flatOrder = [6, 2, 5, 1, 4, 0, 3]    // B E A D G C F
        var out: [Int: Int] = [:]
        if fifths > 0 { for l in sharpOrder.prefix(fifths) { out[l] = 1 } }
        if fifths < 0 { for l in flatOrder.prefix(-fifths) { out[l] = -1 } }
        return out
    }

    // MARK: - Layout

    private mutating func layOut(_ lesson: Lesson) {
        let preferFlats = lesson.keySignature < 0
        let keyAlter = Self.keyAlterations(lesson.keySignature)

        // Header: clef (about 3.5 spaces), key signature, time signature.
        var x = 4.2
        let sharpSteps = [38, 35, 39, 36, 33, 37, 34]   // treble F5 C5 G5 D5 A4 E5 B4
        let flatSteps = [34, 37, 33, 36, 32, 35, 31]    // treble B4 E5 A4 D5 G4 C5 F4
        let count = abs(lesson.keySignature)
        for i in 0..<min(count, 7) {
            let step = lesson.keySignature > 0 ? sharpSteps[i] : flatSteps[i]
            let acc: Accidental = lesson.keySignature > 0 ? .sharp : .flat
            keySignature.append(KeySignatureMark(staff: .treble, x: x, step: step, accidental: acc))
            keySignature.append(KeySignatureMark(staff: .bass, x: x, step: step - 14, accidental: acc))
            x += 1.0
        }
        if count > 0 { x += 0.6 }
        timeSignature.x = x + 0.9
        x += 2.6
        headerWidth = x

        // Horizontal positions: every onset beat and every bar line.
        let barBeats = lesson.beatsPerBar
        let end = lesson.lengthInBeats
        var positions = Set(lesson.events.map(\.beat))
        var b = barBeats
        while b < end - 1e-9 { positions.insert(b); b += barBeats }
        let sorted = positions.sorted()
        let accidentalBeats = Set(lesson.events.enumerated().filter { needsAccidentalRoom($0.element, preferFlats: preferFlats, keyAlter: keyAlter, key: lesson.keySignature) }.map(\.element.beat))
        // Chords with accidentals close together need extra columns of room.
        var accidentalColumns: [Double: Int] = [:]
        for e in lesson.events where accidentalBeats.contains(e.beat) {
            let accSteps = e.notes.filter { needsAccidentalRoom(LessonEvent(beat: e.beat, duration: e.duration, notes: [$0], hand: e.hand), preferFlats: preferFlats, keyAlter: keyAlter, key: lesson.keySignature) }
                .map { n -> Int in let sp = Self.spell(n, preferFlats: preferFlats, key: lesson.keySignature); return sp.octave * 7 + sp.letter }.sorted()
            var cols = 1
            for (a, b) in zip(accSteps, accSteps.dropFirst()) where b - a < 6 { cols += 1 }
            accidentalColumns[e.beat] = max(accidentalColumns[e.beat] ?? 1, min(cols, 3))
        }

        x += 1.2
        var beatX: [Double: Double] = [:]
        for (i, p) in sorted.enumerated() {
            let isBar = p > 0 && abs((p / barBeats).rounded() - p / barBeats) < 1e-9
            if isBar {
                barlines.append(x)
                x += 1.4
            }
            if accidentalBeats.contains(p) { x += 1.0 * Double(accidentalColumns[p] ?? 1) }
            beatX[p] = x
            let next = i + 1 < sorted.count ? sorted[i + 1] : end
            let gap = max(0, next - p)
            x += 1.4 + 2.2 * gap.squareRoot()
        }
        finalBarline = x
        width = x + 1
        beatMarks = beatX.map { (beat: $0.key, x: $0.value) }.sorted { $0.beat < $1.beat }
        beatMarks.append((beat: end, x: finalBarline))

        // Notes, rests, stems.
        // Alteration in force this bar, per staff and diatonic step: a sharp in
        // the right hand doesn't carry to the same note on the bass staff.
        var measureAlter: [Int: Int] = [:]
        var currentBar = -1
        let order = lesson.events.indices.sorted { lesson.events[$0].beat < lesson.events[$1].beat }
        for i in order {
            let e = lesson.events[i]
            let bar = Int((e.beat / barBeats + 1e-9).rounded(.down))
            if bar != currentBar { measureAlter = [:]; currentBar = bar }
            let ex = beatX[e.beat] ?? x
            eventX[i] = ex
            if let d = e.dynamic, !dynamics.contains(where: { abs($0.x - (ex - 0.4)) < 0.01 }) {
                dynamics.append(DynamicMark(x: ex - 0.4, text: d))
            }
            let staff: Staff = e.hand == .left ? .bass : (e.hand == .right ? .treble : ((e.notes.min() ?? 60) >= 60 ? .treble : .bass))
            let (base, dotted) = Self.baseDuration(e.duration)

            if e.isRest {
                // A rest that fills the whole bar is always a whole rest,
                // centred in the bar (in any time signature).
                let fullBar = abs(e.duration - barBeats) < 1e-9
                let kind: RestKind
                if fullBar { kind = .whole } else {
                    switch base {
                    case 4: kind = .whole
                    case 2: kind = .half
                    case 1: kind = .quarter
                    case 0.5: kind = .eighth
                    default: kind = .sixteenth
                    }
                }
                let mid = Self.middleStep(staff)
                let step = kind == .whole ? mid + 2 : mid
                var rx = ex
                if fullBar {
                    let start = bar == 0 ? headerWidth + 1.2 : (barlines.indices.contains(bar - 1) ? barlines[bar - 1] : ex)
                    let stop = barlines.indices.contains(bar) ? barlines[bar] : finalBarline
                    rx = (start + stop) / 2
                }
                rests.append(Rest(staff: staff, x: rx, kind: kind, step: step, dotted: dotted && !fullBar, eventIndex: i))
                continue
            }

            let headKind: HeadKind = base >= 4 ? .whole : (base >= 2 ? .half : .filled)
            var steps: [Int] = []
            for n in e.notes.sorted() {
                let s = Self.spell(n, preferFlats: preferFlats, key: lesson.keySignature)
                let step = s.octave * 7 + s.letter
                let alterKey = step + (staff == .bass ? 10_000 : 0)
                let inForce = measureAlter[alterKey] ?? keyAlter[s.letter] ?? 0
                var accidental: Accidental?
                if s.alter != inForce {
                    accidental = s.alter == 1 ? .sharp : (s.alter == -1 ? .flat : .natural)
                    measureAlter[alterKey] = s.alter
                }
                heads.append(Head(midi: n, staff: staff, step: step, x: ex, kind: headKind, accidental: accidental,
                                  dotted: dotted, ledgers: Self.ledgers(step: step, staff: staff), eventIndex: i))
                steps.append(step)
            }

            let mid = Self.middleStep(staff)
            let chordUp = steps.isEmpty ? true : Double(steps.min()! + steps.max()!) / 2 < Double(mid)
            Self.arrangeChord(&heads, from: heads.count - steps.count, stemUp: chordUp)

            if headKind != .whole, let lo = steps.min(), let hi = steps.max() {
                let up = chordUp
                let length = 7.0
                let flags = base == 0.5 ? 1 : (base == 0.25 ? 2 : 0)
                if up {
                    // Stem reaches at least the middle line.
                    let top = max(Double(hi) + length, Double(mid))
                    stems.append(Stem(staff: staff, x: ex + 0.59, fromStep: Double(lo), toStep: top, up: true, flags: flags, eventIndex: i))
                } else {
                    let bottom = min(Double(lo) - length, Double(mid))
                    stems.append(Stem(staff: staff, x: ex - 0.59, fromStep: Double(hi), toStep: bottom, up: false, flags: flags, eventIndex: i))
                }
            }

            if let f = e.fingers, !f.isEmpty, let lo = steps.min(), let hi = steps.max() {
                // Right hand above the staff, left hand below, clear of the
                // notes and of any stem pointing that way. Rows are evened
                // out across the whole lesson below.
                let above = staff == .treble
                let top = Self.bottomStep(staff) + 8
                let stem = stems.last(where: { $0.eventIndex == i })
                let highest = max(hi, top, Int((stem?.up == true ? stem!.toStep : 0).rounded(.up)) - 1)
                let lowest = min(lo, Self.bottomStep(staff), Int((stem?.up == false ? stem!.toStep : 99).rounded(.down)) + 1)
                // Stack a chord's numbers like its notes: the highest note's
                // finger on top, above the staff and below it alike.
                let byPitch = f.count == e.notes.count
                    ? zip(e.notes, f).sorted { $0.0 < $1.0 }.map(\.1) : f
                for (k, number) in zip(byPitch.indices, byPitch) {
                    let row = above ? k : byPitch.count - 1 - k
                    let base = above ? Double(highest + 4) : Double(lowest - 4)
                    fingers.append(Finger(staff: staff, x: ex, step: base, number: number, eventIndex: i, row: row))
                }
            }
        }

        // One steady row of finger numbers per staff: as far out as the
        // furthest note or stem needs, so the numbers do not bounce around.
        let trebleRow = fingers.filter { $0.staff == .treble }.map(\.step).max()
        let bassRow = fingers.filter { $0.staff == .bass }.map(\.step).min()
        for k in fingers.indices {
            if fingers[k].staff == .treble, let r = trebleRow { fingers[k].step = r + 3 * Double(fingers[k].row) }
            if fingers[k].staff == .bass, let r = bassRow { fingers[k].step = r - 3 * Double(fingers[k].row) }
        }

        // How far the music reaches beyond the staves, so the view can make
        // room for a stack of chord fingers instead of cutting it off.
        // Finger numbers are about 1.25 spaces tall, so half of that again.
        var top = Double(Self.trebleBottom + 8)
        var bottom = Double(Self.bassBottom)
        for h in heads where h.staff == .treble { top = max(top, Double(h.step + 1)) }
        for h in heads where h.staff == .bass { bottom = min(bottom, Double(h.step - 1)) }
        for st in stems where st.staff == .treble { top = max(top, st.toStep) }
        for st in stems where st.staff == .bass { bottom = min(bottom, st.toStep) }
        for f in fingers where f.staff == .treble { top = max(top, f.step + 1.3) }
        for f in fingers where f.staff == .bass { bottom = min(bottom, f.step - 1.3) }
        spaceAbove = max(4, (top - Double(Self.trebleBottom + 8)) / 2 + 0.3)
        spaceBelow = max(5, (Double(Self.bassBottom) - bottom) / 2 + 0.3)
    }

    /// Places a chord's heads and accidentals so nothing collides.
    ///
    /// Heads: walking from the stem's end of the chord, a head one step
    /// (a second) from an un-shifted neighbour moves to the other side of
    /// the stem. Accidentals: from the top down, each takes the first column
    /// with no accidental within 6 steps of it.
    static func arrangeChord(_ heads: inout [Head], from start: Int, stemUp: Bool) {
        let idx = Array(heads.indices.suffix(from: start)).sorted { heads[$0].step < heads[$1].step }
        guard idx.count > 1 else { return }
        let headWidth = 1.18
        let order = stemUp ? idx : idx.reversed()
        var previous: (step: Int, shifted: Bool)?
        for i in order {
            if let p = previous, abs(heads[i].step - p.step) == 1, !p.shifted {
                heads[i].xOffset = stemUp ? headWidth : -headWidth
                previous = (heads[i].step, true)
            } else {
                previous = (heads[i].step, false)
            }
        }
        var columns: [[Int]] = []
        for i in idx.reversed() where heads[i].accidental != nil {
            let step = heads[i].step
            var c = 0
            while c < columns.count, columns[c].contains(where: { abs($0 - step) < 6 }) { c += 1 }
            if c == columns.count { columns.append([]) }
            columns[c].append(step)
            heads[i].accidentalColumn = c
        }
    }

    private func needsAccidentalRoom(_ e: LessonEvent, preferFlats: Bool, keyAlter: [Int: Int], key: Int) -> Bool {
        e.notes.contains { n in
            let s = Self.spell(n, preferFlats: preferFlats, key: key)
            return s.alter != (keyAlter[s.letter] ?? 0) || s.alter != 0
        }
    }

    /// Undotted value and whether it is dotted: 3 -> (2, true).
    public static func baseDuration(_ d: Double) -> (Double, Bool) {
        for base in [4.0, 2, 1, 0.5, 0.25] {
            if abs(d - base) < 1e-9 { return (base, false) }
            if abs(d - base * 1.5) < 1e-9 { return (base, true) }
        }
        return (1, false)
    }

    /// Ledger lines between the staff and a note outside it.
    public static func ledgers(step: Int, staff: Staff) -> [Int] {
        let bottom = bottomStep(staff), top = bottom + 8
        if step <= bottom - 2 { return Array(stride(from: bottom - 2, through: step, by: -2)) }
        if step >= top + 2 { return Array(stride(from: top + 2, through: step, by: 2)) }
        return []
    }
}
