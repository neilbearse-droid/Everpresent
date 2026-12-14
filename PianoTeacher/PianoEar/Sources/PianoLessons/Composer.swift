import Foundation

// Melody Maker: turns notes a kid plays along to a visual beat into a
// lesson they (and their sibling) can read, learn and play.
//
// Rules: onsets snap to the nearest half beat; notes starting on the same
// half beat form a chord; each note lasts until the next one (never past
// the bar line), rounded down to a length we can draw, and the gap is
// filled with rests. Notes below middle C go to the left hand.

public enum Composer {
    public static let prefix = "my-song-"
    public static let grid = 0.5
    /// Lengths we write, longest first (no ties or sixteenths for composing).
    static let lengths: [Double] = [4, 3, 2, 1.5, 1, 0.5]

    /// A note the ear heard, in beats from the start of bar 1.
    public struct Played: Sendable, Equatable {
        public var midi: Int
        public var beat: Double
        public init(midi: Int, beat: Double) {
            self.midi = midi
            self.beat = beat
        }
    }

    /// Converts seconds (from the downbeat of bar 1) to played notes.
    public static func played(_ notes: [(midi: Int, seconds: Double)], tempo: Double) -> [Played] {
        notes.map { Played(midi: $0.midi, beat: $0.seconds * tempo / 60) }
    }

    /// Writes the notes out as a lesson.
    public static func compose(_ played: [Played], title: String, tempo: Double, beatsPerBar: Int, bars: Int,
                               id: String = prefix + UUID().uuidString.prefix(8).lowercased()) -> Lesson {
        let bpb = Double(beatsPerBar)
        let total = bpb * Double(bars)
        // Snap, keep inside the piece and the piano range we draw.
        var byBeat: [Double: Set<Int>] = [:]
        for p in played {
            let b = (p.beat / grid).rounded() * grid
            guard b >= 0, b < total, (36...96).contains(p.midi) else { continue }
            byBeat[b, default: []].insert(p.midi)
        }
        var events: [LessonEvent] = []
        var used: [Hand] = []
        for hand in [Hand.right, Hand.left] {
            let onsets = byBeat.compactMap { beat, notes -> (Double, [Int])? in
                let mine = notes.filter { hand == .right ? $0 >= 60 : $0 < 60 }.sorted()
                return mine.isEmpty ? nil : (beat, mine)
            }.sorted { $0.0 < $1.0 }
            guard !onsets.isEmpty else { continue }
            used.append(hand)
            var cursor = 0.0
            for (i, (beat, notes)) in onsets.enumerated() {
                events += rests(from: cursor, to: beat, bpb: bpb, hand: hand)
                let barEnd = ((beat / bpb).rounded(.down) + 1) * bpb
                let next = i + 1 < onsets.count ? onsets[i + 1].0 : total
                let room = min(next, barEnd) - beat
                let length = lengths.first { $0 <= room + 1e-9 && fits(beat, $0, bpb) } ?? grid
                events.append(LessonEvent(beat: beat, duration: length, notes: notes, hand: hand))
                cursor = beat + length
            }
            events += rests(from: cursor, to: total, bpb: bpb, hand: hand)
        }
        if events.isEmpty {
            events = rests(from: 0, to: total, bpb: bpb, hand: .right)
            used = [.right]
        }
        events.sort { ($0.beat, $0.hand == .right ? 0 : 1) < ($1.beat, $1.hand == .right ? 0 : 1) }
        return Lesson(id: id, title: title, summary: "A song I made up!", order: 0, tempo: tempo,
                      timeSignature: [beatsPerBar, 4], keySignature: 0,
                      hands: used.count == 2 ? .both : used[0], events: events, kind: .song, concept: nil)
    }

    /// A dotted half or dotted quarter only where it reads clearly.
    private static func fits(_ beat: Double, _ length: Double, _ bpb: Double) -> Bool {
        let inBar = beat.truncatingRemainder(dividingBy: bpb)
        if length == 3 { return bpb == 3 || bpb == 4 && inBar == 0 }
        if length == 4 { return bpb == 4 && inBar == 0 }
        return inBar + length <= bpb + 1e-9
    }

    /// Rests from one beat to another, split at bar lines.
    static func rests(from start: Double, to end: Double, bpb: Double, hand: Hand) -> [LessonEvent] {
        var out: [LessonEvent] = []
        var b = start
        while b < end - 1e-9 {
            let barEnd = ((b / bpb).rounded(.down) + 1) * bpb
            let room = min(end, barEnd) - b
            // A whole bar of rest is one rest of the bar's length if we can draw it.
            let length: Double
            if room == bpb, b.truncatingRemainder(dividingBy: bpb) == 0, Lesson.drawableDurations.contains(bpb) {
                length = bpb
            } else {
                length = lengths.first { $0 <= room + 1e-9 && fits(b, $0, bpb) && $0 != 3 } ?? grid
            }
            out.append(LessonEvent(beat: b, duration: length, notes: [], hand: hand))
            b += length
        }
        return out
    }

    /// What the buddy says about the new song.
    public static func reaction(_ lesson: Lesson) -> String {
        let notes = lesson.events.filter { !$0.isRest }
        let pitches = Set(notes.flatMap(\.notes))
        if notes.isEmpty { return "I didn't hear any notes. Play along with the beat and try again!" }
        if pitches.count == 1 { return "One note with lots of rhythm. That's how drummers think! Try adding a second note." }
        if let last = notes.last?.notes.max(), last % 12 == 0 { return "You ended on C, the home note. That makes it sound finished. Real composer move!" }
        if pitches.count >= 6 { return "So many different notes! That's a real melody. Give it a name!" }
        return "That's yours, nobody's ever played it before. Give it a name!"
    }
}
