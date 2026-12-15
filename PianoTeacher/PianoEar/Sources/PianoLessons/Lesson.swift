import Foundation
import PianoEar

/// Which hand plays an event. Decides the staff: right = treble, left = bass.
public enum Hand: String, Codable, Sendable, CaseIterable {
    case right, left, both
}

/// One note, chord or rest in a lesson.
///
/// Beats are quarter notes: duration 4 is a whole note, 2 a half, 1 a
/// quarter, 0.5 an eighth; 3, 1.5 and 0.75 are the dotted versions.
public struct LessonEvent: Codable, Sendable, Equatable {
    /// Start, in beats from the beginning of the lesson.
    public var beat: Double
    public var duration: Double
    /// MIDI notes played together. Empty means a rest.
    public var notes: [Int]
    public var hand: Hand
    /// Finger numbers (1 = thumb ... 5 = little finger), same order as
    /// `notes`. Optional; shown above or below the notes.
    public var fingers: [Int]?
    /// A dynamic marking that starts here: "pp", "p", "mp", "mf", "f",
    /// "ff", or "cresc." / "dim.". Optional; drawn under the staff.
    public var dynamic: String?

    public var isRest: Bool { notes.isEmpty }

    public init(beat: Double, duration: Double, notes: [Int], hand: Hand, fingers: [Int]? = nil, dynamic: String? = nil) {
        self.beat = beat; self.duration = duration; self.notes = notes; self.hand = hand; self.fingers = fingers
        self.dynamic = dynamic
    }

    private enum CodingKeys: String, CodingKey { case beat, duration, notes, hand, fingers, dynamic }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        beat = try c.decode(Double.self, forKey: .beat)
        duration = try c.decode(Double.self, forKey: .duration)
        notes = try c.decodeIfPresent([Int].self, forKey: .notes) ?? []
        hand = try c.decodeIfPresent(Hand.self, forKey: .hand) ?? .right
        fingers = try c.decodeIfPresent([Int].self, forKey: .fingers)
        dynamic = try c.decodeIfPresent(String.self, forKey: .dynamic)
    }
}

/// The three kinds of lesson in a unit, always in this order: learn the
/// idea, practise it, then use it in real music.
public enum LessonKind: String, Codable, Sendable, CaseIterable, Comparable {
    /// Pip explains one concept in small steps, checking each one.
    case learn
    /// Quick, varied drills on the concept, mixed with review.
    case practice
    /// A real piece that uses it.
    case song

    public static func < (a: LessonKind, b: LessonKind) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// A lesson as stored in JSON (see `Lessons/*.json`).
public struct Lesson: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    /// One line shown on the lesson card.
    public var summary: String
    /// Position in the curriculum (lessons unlock in this order later).
    public var order: Int
    /// Beats per minute, for play mode (phase 4). Wait mode ignores it.
    public var tempo: Double
    /// [beats per bar, beat unit], for example [4, 4] or [3, 4].
    public var timeSignature: [Int]
    /// Number of sharps (positive) or flats (negative) in the key signature.
    public var keySignature: Int
    public var hands: Hand
    public var events: [LessonEvent]
    /// What sort of lesson it is on the path (see `LessonKind`). Missing
    /// means a song.
    public var kind: LessonKind? = nil
    /// The concept a learn or practice lesson teaches (see `Concepts`).
    public var concept: String? = nil

    public var lessonKind: LessonKind { kind ?? .song }

    /// Length of one bar, in quarter-note beats.
    public var beatsPerBar: Double {
        // A zero or negative top number would make every bar zero beats long
        // (and loops over bars never end).
        guard timeSignature.count == 2, timeSignature[0] > 0, timeSignature[1] > 0 else { return 4 }
        return Double(timeSignature[0]) * 4 / Double(timeSignature[1])
    }

    /// End of the last event, in beats.
    public var lengthInBeats: Double { events.map { $0.beat + $0.duration }.max() ?? 0 }

    public var barCount: Int { Int((lengthInBeats / beatsPerBar).rounded(.up)) }
}

// MARK: - Validation

public extension Lesson {
    /// Durations the renderer can draw.
    static let drawableDurations: Set<Double> = [4, 3, 2, 1.5, 1, 0.75, 0.5, 0.375, 0.25]

    /// Everything wrong with this lesson, in words. Empty means it is fine.
    func problems(range: ClosedRange<Int> = 36...96) -> [String] {
        var out: [String] = []
        if id.isEmpty { out.append("missing id") }
        if title.isEmpty { out.append("missing title") }
        if events.isEmpty { out.append("no events") }
        if timeSignature.count != 2 || ![2, 4, 8].contains(timeSignature[1]) || timeSignature[0] < 1 {
            out.append("time signature \(timeSignature) is not supported")
        }
        if abs(keySignature) > 7 { out.append("key signature \(keySignature) out of range") }
        if tempo <= 0 { out.append("tempo must be positive") }
        for (i, e) in events.enumerated() {
            let label = "event \(i) (beat \(e.beat))"
            if !Lesson.drawableDurations.contains(e.duration) { out.append("\(label): duration \(e.duration) cannot be drawn") }
            if e.beat < 0 { out.append("\(label): negative beat") }
            for n in e.notes where !range.contains(n) { out.append("\(label): note \(n) is outside \(range)") }
            if let f = e.fingers {
                if f.count != e.notes.count { out.append("\(label): \(f.count) fingers for \(e.notes.count) notes") }
                if f.contains(where: { !(1...5).contains($0) }) { out.append("\(label): fingers must be 1 to 5") }
            }
            // A note must not cross a bar line (ties are not supported yet).
            let barStart = (e.beat / beatsPerBar).rounded(.down) * beatsPerBar
            if e.beat + e.duration > barStart + beatsPerBar + 1e-9 { out.append("\(label): crosses a bar line") }
        }
        // Within one hand, events must follow each other without overlapping.
        for hand in Hand.allCases {
            let mine = events.filter { $0.hand == hand }.sorted { $0.beat < $1.beat }
            for (a, b) in zip(mine, mine.dropFirst()) where a.beat + a.duration > b.beat + 1e-9 {
                out.append("\(hand.rawValue) hand: event at beat \(a.beat) overlaps the one at \(b.beat)")
            }
        }
        // Each hand's bars should be full.
        for hand in Hand.allCases {
            let mine = events.filter { $0.hand == hand }
            guard !mine.isEmpty else { continue }
            let total = mine.reduce(0) { $0 + $1.duration }
            let bars = (total / beatsPerBar)
            if abs(bars - bars.rounded()) > 1e-9 { out.append("\(hand.rawValue) hand: \(total) beats do not fill whole bars") }
        }
        return out
    }
}

// MARK: - Library

/// The lessons bundled with the app.
public enum LessonLibrary {
    /// All bundled lessons, loaded once.
    public static let all: [Lesson] = bundled()

    /// All bundled lessons in curriculum order. Lessons that fail to decode
    /// are reported to the console and skipped.
    public static func bundled() -> [Lesson] {
        guard let folder = Bundle.module.url(forResource: "Lessons", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        let decoder = JSONDecoder()
        var lessons: [Lesson] = []
        for file in files where file.pathExtension == "json" {
            do {
                lessons.append(try decoder.decode(Lesson.self, from: Data(contentsOf: file)))
            } catch {
                print("Lesson \(file.lastPathComponent) failed to load: \(error)")
            }
        }
        return lessons.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }
}
