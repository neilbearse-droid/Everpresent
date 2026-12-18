import Foundation
import PianoEar

/// Where to put a hand before playing: which key the thumb sits on, and
/// the five keys under the fingers. Worked out from the finger numbers in
/// the music, so the teacher can say "Right thumb on middle C" before the
/// first note and "Move your right thumb to G" when the hand has to move.
public struct HandPosition: Sendable, Equatable {
    public var hand: Hand
    /// The key under the thumb (finger 1).
    public var thumb: Int
    /// Key for each finger 1...5 (index 0 = thumb).
    public var keys: [Int]

    /// "Right thumb on middle C", "Left pinky on the C below middle C".
    public var sentence: String {
        let side = hand == .left ? "Left" : "Right"
        // Left-hand beginner positions are usually taught by the pinky.
        if hand == .left, let pinky = keys.last, Self.isWhite(pinky) {
            return "\(side) pinky on \(Self.describe(pinky)), thumb on \(Self.describe(thumb))"
        }
        return "\(side) thumb on \(Self.describe(thumb))"
    }

    /// Kid-friendly key names: "middle C", "the G above middle C",
    /// "the C below middle C", "high E", "low F".
    public static func describe(_ midi: Int) -> String {
        if midi == 60 { return "middle C" }
        let name = Piano.name(midi).filter { !$0.isNumber && $0 != "-" }
            .replacingOccurrences(of: "#", with: "♯")
        if midi > 60 && midi < 72 { return "the \(name) above middle C" }
        if midi < 60 && midi >= 48 { return "the \(name) below middle C" }
        if midi == 72 { return "the C above middle C" }
        return midi > 60 ? "high \(name)" : "low \(name)"
    }

    static func isWhite(_ midi: Int) -> Bool { !Piano.isBlack(midi) }

    /// Moves `steps` white keys up (or down if negative) from a key.
    static func whiteStep(from midi: Int, _ steps: Int) -> Int {
        var m = midi
        var left = abs(steps)
        while left > 0 {
            m += steps > 0 ? 1 : -1
            if isWhite(m) { left -= 1 }
        }
        return m
    }

    /// The position implied by one fingered note: a finger on a key puts
    /// the thumb that many white keys away (down for the right hand, up for
    /// the left, whose thumb is its highest finger).
    static func implied(hand: Hand, note: Int, finger: Int) -> HandPosition? {
        guard (1...5).contains(finger), hand != .both else { return nil }
        // A black key under a finger: measure from the white key beside it.
        let anchor = isWhite(note) ? note : (hand == .right ? note - 1 : note + 1)
        let thumb: Int
        let keys: [Int]
        if hand == .right {
            thumb = finger == 1 ? note : whiteStep(from: anchor, -(finger - 1))
            keys = (0..<5).map { $0 == finger - 1 ? note : whiteStep(from: thumb, $0) }
        } else {
            thumb = finger == 1 ? note : whiteStep(from: anchor, finger - 1)
            keys = (0..<5).map { $0 == finger - 1 ? note : whiteStep(from: thumb, -$0) }
        }
        return HandPosition(hand: hand, thumb: thumb, keys: keys)
    }

    /// A position change at a beat.
    public struct Move: Sendable, Equatable {
        public var beat: Double
        public var position: HandPosition
    }

    /// Each hand's starting position and every later move, from the
    /// fingering in the music. Hands with no fingering get a position from
    /// their notes when they fit under five fingers.
    public static func plan(for lesson: Lesson) -> [Hand: [Move]] {
        var out: [Hand: [Move]] = [:]
        for hand in [Hand.right, .left] {
            let events = lesson.events.filter { !$0.isRest && ($0.hand == hand) }
            guard !events.isEmpty else { continue }
            var moves: [Move] = []
            for e in events {
                guard let fingers = e.fingers, fingers.count == e.notes.count else { continue }
                // The lowest-numbered finger is the most reliable anchor.
                guard let (note, finger) = zip(e.notes, fingers).min(by: { $0.1 < $1.1 }),
                      let p = implied(hand: hand, note: note, finger: finger) else { continue }
                if moves.last?.position.thumb != p.thumb {
                    // Fingering that only reaches past the hand (a stretch
                    // or crossing) on one note isn't a new position.
                    moves.append(Move(beat: e.beat, position: p))
                }
            }
            if moves.isEmpty {
                // No fingering: five fingers from the lowest (right) or
                // highest (left) note, if everything fits.
                let notes = events.flatMap(\.notes)
                guard let lo = notes.min(), let hi = notes.max() else { continue }
                let thumb = hand == .right ? lo : hi
                let anchor = isWhite(thumb) ? thumb : thumb + (hand == .right ? -1 : 1)
                if let p = implied(hand: hand, note: anchor, finger: 1), hi - lo <= 8 {
                    moves.append(Move(beat: events[0].beat, position: p))
                }
            }
            // Drop one-note blips: a "move" that comes straight back.
            var cleaned: [Move] = []
            for (i, m) in moves.enumerated() {
                if i > 0, i + 1 < moves.count, moves[i - 1].position.thumb == moves[i + 1].position.thumb,
                   moves[i + 1].beat - m.beat <= 1 { continue }
                if cleaned.last?.position.thumb == m.position.thumb { continue }
                cleaned.append(m)
            }
            if !cleaned.isEmpty { out[hand] = cleaned }
        }
        return out
    }

    /// Where the hands start, right hand first.
    public static func start(of lesson: Lesson) -> [HandPosition] {
        let p = plan(for: lesson)
        return [Hand.right, .left].compactMap { p[$0]?.first?.position }
    }

    /// What to say before playing: "Right thumb on middle C." or both
    /// hands joined with "and".
    public static func instruction(_ positions: [HandPosition]) -> String? {
        guard !positions.isEmpty else { return nil }
        return positions.map(\.sentence).joined(separator: ". ") + "."
    }
}
