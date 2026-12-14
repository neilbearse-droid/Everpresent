import Foundation

// Piano Partners: duets for two players at one piano. The top part (primo)
// is the "right hand" of the lesson and the bottom part (secondo) the "left
// hand", so the ear checks both parts together exactly as it checks two
// hands.
//
// - Every hands-together song becomes a duet: one player takes each hand.
// - Every one-hand tune in a major key gets a simple bottom part written
//   for it: the chord's root on beat 1 and its fifth on beat 3 (oom-pah),
//   choosing I, IV or V in each bar to fit the melody.
//
// Playing with someone is the best rhythm training there is: you can't stop
// for a slip, because your partner keeps going.

public enum Duets {
    public static let prefix = "duet:"

    /// All duets, in course order.
    public static let all: [Lesson] = LessonLibrary.all.compactMap(make)

    public static func lesson(_ id: String) -> Lesson? {
        guard id.hasPrefix(prefix) else { return nil }
        return all.first { $0.id == id }
    }

    /// Whether this duet's bottom part was written by the app (one-hand tunes).
    public static func hasWrittenPart(_ duet: Lesson) -> Bool { duet.summary.hasPrefix("New bottom part") }

    static func make(_ song: Lesson) -> Lesson? {
        guard song.lessonKind == .song else { return nil }
        var duet = song
        duet.id = prefix + song.id
        duet.title = "\(song.title) (duet)"
        if song.hands == .both {
            duet.summary = "One hand each: top part right hand, bottom part left hand"
            return duet.problems().isEmpty ? duet : nil
        }
        guard song.hands == .right, let bottom = secondo(for: song) else { return nil }
        duet.events = song.events + bottom
        duet.hands = .both
        guard bottom.contains(where: { !$0.isRest }) else { return nil }
        duet.summary = "New bottom part: one or two notes a bar"
        return duet.problems().isEmpty ? duet : nil
    }

    // MARK: Writing a bottom part

    /// Root (and fifth) of I, IV or V in each bar, low on the piano.
    static func secondo(for song: Lesson) -> [LessonEvent]? {
        let melody = song.events.filter { !$0.isRest }
        guard let lowest = melody.flatMap(\.notes).min(), lowest >= 57,
              let last = melody.last?.notes.max() else { return nil }
        // Major keys only: the tune should end on its home note.
        let tonic = ((song.keySignature * 7) % 12 + 12) % 12
        guard last % 12 == tonic else { return nil }
        let bpb = song.beatsPerBar
        guard song.timeSignature.last == 4, bpb == 4 || bpb == 3 || bpb == 2 else { return nil }   // not 6/8

        let chords = [0, 5, 7].map { (tonic + $0) % 12 }            // I, IV, V roots
        func tones(_ root: Int) -> Set<Int> { [root, (root + 4) % 12, (root + 7) % 12] }
        var out: [LessonEvent] = []
        let bars = song.barCount
        for bar in 0..<bars {
            let start = Double(bar) * bpb
            let inBar = melody.filter { $0.beat >= start - 1e-9 && $0.beat < start + bpb - 1e-9 }
            var best = chords[0], bestScore = -1.0
            for root in chords {
                var score = 0.0
                for e in inBar {
                    let weight = e.duration * (abs(e.beat - start) < 1e-9 ? 2 : 1)
                    for n in e.notes where tones(root).contains(n % 12) { score += weight }
                }
                if root == tonic { score += 0.1 }                    // ties go home
                if score > bestScore + 1e-9 { best = root; bestScore = score }
            }
            if bar == bars - 1 { best = tonic }                      // end at home
            var low = 48 + best                                      // C3 and up…
            if low > 52 { low -= 12 }                                // …kept in F2–E3
            // Chord tones to choose from: root, fifth, third.
            let options = [low, low + 7, low + (best == tonic || best == chords[1] || best == chords[2] ? 4 : 3)]
            /// A bass note the ear can't confuse with the tune: no tune note
            /// starting while it sounds an octave or a twelfth above it
            /// (its overtones would hide that note).
            func safe(_ b: Int, at t: Double) -> Bool {
                !melody.contains { e in
                    e.beat >= t - 1e-9 && e.beat < t + 1 - 1e-9
                        && e.notes.contains { $0 > b && (($0 - b) % 12 == 0 || ($0 - b) % 12 == 7) }
                }
            }
            func note(at t: Double, prefer: [Int]) -> LessonEvent {
                if let b = prefer.first(where: { safe($0, at: t) }) {
                    return LessonEvent(beat: t, duration: 1, notes: [b], hand: .left)
                }
                return LessonEvent(beat: t, duration: 1, notes: [], hand: .left)
            }
            if bpb == 4 {
                out += [note(at: start, prefer: options),
                        LessonEvent(beat: start + 1, duration: 1, notes: [], hand: .left),
                        note(at: start + 2, prefer: [options[1], options[2], options[0]]),
                        LessonEvent(beat: start + 3, duration: 1, notes: [], hand: .left)]
            } else {
                out += [note(at: start, prefer: options),
                        LessonEvent(beat: start + 1, duration: bpb - 1, notes: [], hand: .left)]
            }
        }
        return out
    }

    // MARK: Partners

    /// Badge and XP for each player when a duet is finished.
    public static let xp = 20

    /// What the buddy says before a duet.
    public static func intro(top: String, bottom: String) -> String {
        "\(top) plays the top part, \(bottom) plays the bottom part. Listen to each other, and if one of you slips, keep going together!"
    }
}
