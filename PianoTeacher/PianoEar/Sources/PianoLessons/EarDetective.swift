import Foundation

// Ear Detective: play by ear. The buddy plays the start of a tune the kid
// knows, with no music on screen. The kid works it out on the keys, note by
// note, with "higher / lower" clues. Playing by ear joins the ear to the
// fingers: it's how musicians learn songs they love and how improvising
// starts. Most piano lessons skip it.

public enum EarDetective {
    public enum Rank: Int, CaseIterable, Sendable, Identifiable {
        case rookie = 3, detective = 5, inspector = 8
        public var id: Int { rawValue }
        /// Notes to find.
        public var length: Int { rawValue }
        public var title: String {
            switch self {
            case .rookie: "Rookie"
            case .detective: "Detective"
            case .inspector: "Inspector"
            }
        }
        public var detail: String {
            switch self {
            case .rookie: "3 notes, tunes from your first lessons"
            case .detective: "5 notes, any tune you know"
            case .inspector: "8 notes, and they might be in a new key!"
            }
        }
    }

    /// One mystery tune.
    public struct Case: Sendable, Equatable, Identifiable {
        public var lessonID: String
        public var title: String
        public var rank: Rank
        /// Semitones the tune was moved (inspector cases).
        public var transpose: Int
        public var notes: [Int]
        public var beats: [Double]
        public var tempo: Double
        public var id: String { "case:\(lessonID)~\(rank.rawValue)~\(transpose)" }

        /// The tune as a one-line lesson, for the buddy's demo.
        public var lesson: Lesson {
            var events: [LessonEvent] = []
            for (i, n) in notes.enumerated() {
                let next = i + 1 < beats.count ? beats[i + 1] : beats[i] + 1
                events.append(LessonEvent(beat: beats[i] - beats[0], duration: max(0.5, next - beats[i]), notes: [n], hand: .right))
            }
            return Lesson(id: id, title: title, summary: "", order: 0, tempo: tempo, timeSignature: [4, 4],
                          keySignature: 0, hands: .right, events: events, kind: .song, concept: nil)
        }
    }

    /// The top note of each step of a song's tune (right hand), with its beat.
    static func melody(_ song: Lesson) -> [(note: Int, beat: Double)] {
        let tune = song.hands == .left ? song.events : song.events.filter { $0.hand != .left }
        var byBeat: [Double: Int] = [:]
        for e in tune where !e.isRest { byBeat[e.beat] = max(byBeat[e.beat] ?? 0, e.notes.max()!) }
        return byBeat.sorted { $0.key < $1.key }.map { (note: $0.value, beat: $0.key) }
    }

    /// Songs a kid can recognise (course songs), easiest first.
    static let songs: [Lesson] = LessonLibrary.all.filter { $0.lessonKind == .song }

    /// Every case of a rank: the opening of each song, as long as it's a
    /// real tune (it moves, and stays within an octave and a bit).
    public static func cases(_ rank: Rank) -> [Case] {
        let pool = rank == .rookie ? Array(songs.prefix(12)) : songs
        return pool.compactMap { song in
            let m = melody(song)
            guard m.count >= rank.length else { return nil }
            let opening = Array(m.prefix(rank.length))
            let notes = opening.map(\.note)
            guard Set(notes).count >= 2, notes.max()! - notes.min()! <= 14 else { return nil }
            // Inspectors: up a fourth or down a fifth, by song (but stay in range).
            var shift = 0
            if rank == .inspector {
                shift = Studio.seed(song.id) % 2 == 0 ? 5 : -7
                if notes.max()! + shift > 79 || notes.min()! + shift < 53 { shift = 0 }
            }
            return Case(lessonID: song.id, title: song.title, rank: rank, transpose: shift,
                        notes: notes.map { $0 + shift }, beats: opening.map(\.beat), tempo: song.tempo)
        }
    }

    /// Today's case of a rank: one not solved yet if there is one.
    public static func next(_ rank: Rank, solved: Set<String>, seed: String) -> Case? {
        let all = cases(rank)
        let open = all.filter { !solved.contains($0.id) }
        let pool = open.isEmpty ? all : open
        guard !pool.isEmpty else { return nil }
        return pool[Int(Studio.seed(seed + "\(rank.rawValue)") % UInt64(pool.count))]
    }

    /// The clue for a wrong note.
    public static func clue(heard: Int, target: Int) -> String {
        let gap = target - heard
        if gap == 0 { return "That's it!" }
        let direction = gap > 0 ? "higher ⬆️" : "lower ⬇️"
        switch abs(gap) {
        case 1...2: return "So close! Just a little \(direction)"
        case 3...5: return "Warm! Go \(direction)"
        case 12: return "Right note name, wrong octave! Go \(direction)"
        default: return "Cold. Go \(direction)"
        }
    }

    /// Stars: three for no more than one wrong note per note found.
    public static func stars(wrong: Int, hints: Int, length: Int) -> Int {
        let cost = wrong + 2 * hints
        if cost <= length / 2 { return 3 }
        if cost <= length * 2 { return 2 }
        return 1
    }

    public static let xpPerNote = 3
}
