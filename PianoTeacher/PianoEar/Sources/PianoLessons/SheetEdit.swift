import Foundation

// Fixing a page the reader got wrong: moving through its notes and changing
// them one at a time. Pure logic, so it is tested without the iPad.

extension SheetScore {
    /// Every note and rest in reading order: bar by bar, right hand first.
    public var refs: [Ref] {
        var out: [Ref] = []
        for (m, measure) in measures.enumerated() {
            for hand in [Hand.right, .left] {
                for i in measure[hand].indices { out.append(Ref(measure: m, hand: hand, index: i)) }
            }
        }
        return out
    }

    public func item(_ ref: Ref) -> Item? {
        guard measures.indices.contains(ref.measure) else { return nil }
        let items = measures[ref.measure][ref.hand]
        return items.indices.contains(ref.index) ? items[ref.index] : nil
    }

    /// How many beats each hand fills in bar `m`, when it doesn't match the
    /// time signature (the first bar may be a short pickup).
    public func problems(inBar m: Int) -> [Hand: Double] {
        guard measures.indices.contains(m) else { return [:] }
        var out: [Hand: Double] = [:]
        for hand in [Hand.right, .left] {
            let items = measures[m][hand]
            guard !items.isEmpty else { continue }
            let beats = items.reduce(0) { $0 + $1.beats }
            if abs(beats - barBeats) > 1e-6 && !(m == 0 && beats < barBeats) { out[hand] = beats }
        }
        return out
    }

    public enum Edit: Sendable, Equatable {
        /// Moves every note by `semitones` (12 is an octave).
        case shift(Int)
        case shorter, longer, toggleDot
        /// Adds a note on top of the chord, `semitones` above its top note.
        case addAbove(Int)
        case removeTop
        case makeRest
        /// A copy of this note straight after it.
        case duplicate
        case delete
        case deleteBar
        /// An empty bar (a whole-bar rest in each hand) after this bar.
        case addBar
    }

    /// Applies `edit` at `ref` and returns where the selection should go.
    @discardableResult
    public mutating func apply(_ edit: Edit, at ref: Ref) -> Ref? {
        guard var item = item(ref) else { return nil }
        let flats = keySignature < 0
        func put(_ new: Item) { set(ref.hand, in: ref.measure) { $0[ref.index] = new } }
        switch edit {
        case .shift(let n):
            guard !item.isRest else { return ref }
            let moved = item.midi.map { $0 + n }
            guard moved.allSatisfy({ (21...108).contains($0) }) else { return ref }
            item.notes = moved.map { Self.name($0, flats: flats) }
            put(item)
        case .shorter:
            if let s = item.duration.shorter { item.duration = s; put(item) }
        case .longer:
            if let l = item.duration.longer { item.duration = l; put(item) }
        case .toggleDot:
            item.dotted.toggle(); put(item)
        case .addAbove(let n):
            let top = item.midi.max() ?? (ref.hand == .left ? 48 : 60) - n
            guard top + n <= 108 else { return ref }
            item.notes.append(Self.name(top + n, flats: flats))
            item.fingers = []
            put(item)
        case .removeTop:
            // Find the top note in `notes` itself: `midi` skips names that don't
            // parse, so its indexes can point at the wrong note.
            guard item.notes.count > 1, let top = item.midi.max(),
                  let i = item.notes.firstIndex(where: { SheetScore.midi($0) == top }) else { return ref }
            item.notes.remove(at: i)
            item.fingers = []
            put(item)
        case .makeRest:
            item.notes = []; item.fingers = []; put(item)
        case .duplicate:
            set(ref.hand, in: ref.measure) { $0.insert(item, at: ref.index + 1) }
            return Ref(measure: ref.measure, hand: ref.hand, index: ref.index + 1)
        case .delete:
            set(ref.hand, in: ref.measure) { $0.remove(at: ref.index) }
            let left = measures[ref.measure][ref.hand].count
            if left > 0 { return Ref(measure: ref.measure, hand: ref.hand, index: min(ref.index, left - 1)) }
            return refs.last { ($0.measure, $0.hand == .right ? 0 : 1) <= (ref.measure, ref.hand == .right ? 0 : 1) } ?? refs.first
        case .deleteBar:
            guard measures.count > 1 else { return ref }
            measures.remove(at: ref.measure)
            let m = min(ref.measure, measures.count - 1)
            return refs.first { $0.measure == m } ?? refs.first
        case .addBar:
            let rest = Self.rests(filling: barBeats)
            let hasLeft = measures.contains { !$0.left.isEmpty }
            measures.insert(Measure(right: rest, left: hasLeft ? rest : []), at: ref.measure + 1)
            return Ref(measure: ref.measure + 1, hand: .right, index: 0)
        }
        return ref
    }

    private mutating func set(_ hand: Hand, in m: Int, _ change: (inout [Item]) -> Void) {
        if hand == .left { change(&measures[m].left) } else { change(&measures[m].right) }
    }

    /// Rests that fill `beats` (longest first).
    static func rests(filling beats: Double) -> [Item] {
        var left = beats
        var out: [Item] = []
        for length in Length.allCases {
            for dotted in [true, false] {
                let b = length.beats * (dotted ? 1.5 : 1)
                while left >= b - 1e-9 && b > 0 {
                    out.append(Item(notes: [], duration: length, dotted: dotted))
                    left -= b
                }
            }
        }
        return out
    }

    /// A short spoken-style description, e.g. "C4 + E4, quarter note".
    public func describe(_ ref: Ref) -> String {
        guard let item = item(ref) else { return "" }
        let kind = (item.dotted ? "dotted " : "") + item.duration.rawValue
        if item.isRest { return "\(kind) rest" }
        let names = zip(item.notes, item.midi).sorted { $0.1 < $1.1 }.map(\.0)
        return names.joined(separator: " + ") + ", \(kind) note"
    }
}
