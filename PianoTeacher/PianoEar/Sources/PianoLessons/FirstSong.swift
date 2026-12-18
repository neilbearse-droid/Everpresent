import Foundation

// The very first time someone sits at the piano: five minutes from "which
// key is which?" to playing a real song, then hearing it played back with a
// left-hand accompaniment. Pure data and arithmetic; the screens are in the
// app (FirstSongView).
//
// The song is "Mary Had a Little Lamb" (traditional, public domain) in C
// position: right thumb on middle C, one finger per white key up to G, so
// no hand ever moves.

public enum FirstSong {
    public static let title = "Mary Had a Little Lamb"

    /// Right hand in C position: finger 1 (thumb) on middle C … 5 on G.
    public static let position: [Int: Int] = [60: 1, 62: 2, 64: 3, 65: 4, 67: 5]
    public static let fingerNames = [1: "thumb", 2: "pointer finger", 3: "middle finger", 4: "ring finger", 5: "pinky"]

    public struct Note: Sendable, Equatable {
        public var midi: Int
        /// Beats from the start (4/4).
        public var beat: Double
        public var beats: Double
        public var finger: Int { position[midi] ?? 0 }
    }

    /// The whole tune.
    public static let notes: [Note] = {
        // (midi, beats)
        let tune: [(Int, Double)] = [
            (64, 1), (62, 1), (60, 1), (62, 1), (64, 1), (64, 1), (64, 2),
            (62, 1), (62, 1), (62, 2), (64, 1), (67, 1), (67, 2),
            (64, 1), (62, 1), (60, 1), (62, 1), (64, 1), (64, 1), (64, 1), (64, 1),
            (62, 1), (62, 1), (64, 1), (62, 1), (60, 4),
        ]
        var beat = 0.0
        return tune.map { m, b in defer { beat += b }; return Note(midi: m, beat: beat, beats: b) }
    }()

    /// The tune in three bite-sized bits, as index ranges into `notes`.
    /// The third is long but mostly the first again.
    public static let phrases: [Range<Int>] = [0..<7, 7..<13, 13..<26]
    public static let phraseNames = ["Bit 1: “Mary had a little lamb”", "Bit 2: “little lamb, little lamb”", "Bit 3: the ending"]

    /// Left-hand chord per bar (root position, around C3), for the play-back.
    static let barChords: [[Int]] = [
        [48, 52, 55], [48, 52, 55], [43, 47, 50], [48, 52, 55],
        [48, 52, 55], [48, 52, 55], [43, 47, 50], [48, 52, 55],
    ]

    /// Finger walk: up the five fingers and back down to the thumb.
    public static let walk: [Int] = [60, 62, 64, 65, 67, 65, 64, 62, 60]

    /// What the teacher plays to demonstrate `range` of the tune: the
    /// melody alone, at a gentle 96 beats a minute.
    public static func demo(_ range: Range<Int>, beatSeconds: Double = 0.625) -> [(midi: Int, start: Double, duration: Double, index: Int)] {
        guard let first = range.first else { return [] }
        let start = notes[first].beat
        return range.map { i in
            let n = notes[i]
            return (n.midi, (n.beat - start) * beatSeconds, n.beats * beatSeconds * 0.92, i)
        }
    }

    /// A steady beat length close to how fast the player went. `gaps` are the
    /// seconds between their notes (wait mode, so slow and uneven). Kept
    /// between a calm 0.55 s and a lively 0.4 s a beat, so the play-back
    /// always sounds like music.
    public static func beatSeconds(fromGaps gaps: [Double]) -> Double {
        let usable = gaps.filter { $0 > 0.05 && $0 < 4 }.sorted()
        guard !usable.isEmpty else { return 0.5 }
        let median = usable[usable.count / 2]
        // A kid reading glowing keys is slower than they'd play by heart.
        return min(0.55, max(0.4, median * 0.6))
    }

    /// The play-back: the player's tune on a steady beat with a left hand
    /// under it: a low note on beats 1 and 3 and the chord on beats 2 and 4
    /// ("oom-pah"), with a held chord at the end. Each entry's `index` is the
    /// melody note it belongs to, or -1 for the accompaniment.
    public static func playback(beatSeconds b: Double) -> [(midi: Int, start: Double, duration: Double, index: Int)] {
        var out: [(midi: Int, start: Double, duration: Double, index: Int)] = []
        for (i, n) in notes.enumerated() {
            out.append((n.midi, n.beat * b, n.beats * b * 0.95, i))
        }
        let bars = Int((notes.last.map { $0.beat + $0.beats } ?? 0) / 4)
        for bar in 0..<min(bars, barChords.count) {
            let chord = barChords[bar]
            let t = Double(bar) * 4 * b
            let isLast = bar == bars - 1
            let bass = chord[0] - 12 >= 36 ? chord[0] - 12 : chord[0]
            out.append((bass, t, (isLast ? 4 : 2) * b, -1))
            if isLast {
                for m in chord { out.append((m, t, 4 * b, -1)) }
            } else {
                for m in chord.dropFirst() { out.append((m, t + b, 0.9 * b, -1)) }
                out.append((chord[0] - 5, t + 2 * b, 2 * b, -1))
                for m in chord.dropFirst() { out.append((m, t + 3 * b, 0.9 * b, -1)) }
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// The song as a lesson, so the usual tools (and tests) can play it.
    public static var lesson: Lesson {
        Lesson(id: "first-song", title: title, summary: "Your first song", order: 0, tempo: 96,
               timeSignature: [4, 4], keySignature: 0, hands: .right,
               events: notes.map { LessonEvent(beat: $0.beat, duration: $0.beats, notes: [$0.midi], hand: .right, fingers: [$0.finger]) })
    }

    // MARK: Who has had their first song

    static func key(_ id: UUID?) -> String { "firstSongDone-\(id?.uuidString ?? "none")" }
    public static func isDone(for id: UUID?, in defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key(id)) }
    public static func markDone(for id: UUID?, in defaults: UserDefaults = .standard) { defaults.set(true, forKey: key(id)) }
}
