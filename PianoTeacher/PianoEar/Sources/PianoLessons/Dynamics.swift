import Foundation

// Loud and soft. The microphone can't measure exact loudness (it depends on
// the room and where the iPad sits), but it can compare one note with
// another. So each kid first shows their own soft and loud, and every note
// after that is judged against those.

public enum Dynamics {
    /// Softest to loudest.
    public enum Level: String, Codable, Sendable, CaseIterable, Comparable {
        case pp, p, mp, mf, f, ff

        public var isSoft: Bool { self <= .mp }
        public var name: String {
            switch self {
            case .pp: "pianissimo (very soft)"
            case .p: "piano (soft)"
            case .mp: "mezzo piano (medium soft)"
            case .mf: "mezzo forte (medium loud)"
            case .f: "forte (loud)"
            case .ff: "fortissimo (very loud)"
            }
        }

        public static func < (a: Level, b: Level) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    }

    /// One kid's soft and loud on this piano, in dB above the noise floor.
    public struct Range: Codable, Sendable, Equatable {
        public var soft: Float
        public var loud: Float
        public init(soft: Float, loud: Float) { self.soft = soft; self.loud = loud }

        public var spread: Float { loud - soft }
        public var middle: Float { (soft + loud) / 2 }
        /// Enough difference to tell loud from soft reliably.
        public var isUsable: Bool { spread >= 6 }

        /// Where a note sits from 0 (their softest) to 1 (their loudest).
        public func position(_ db: Float) -> Double {
            guard spread > 0 else { return 0.5 }
            return Double(max(0, min(1, (db - soft) / spread)))
        }

        /// The marking a note sounded like.
        public func level(_ db: Float) -> Level {
            let p = position(db)
            return Level.allCases[min(5, Int(p * 6))]
        }

        /// Soft enough for a soft marking, loud enough for a loud one.
        /// Generous: anything on the right side of the middle counts.
        public func matches(_ db: Float, _ target: Level) -> Bool {
            let margin = spread * 0.08
            return target.isSoft ? db <= middle - margin : db >= middle + margin
        }
    }

    /// Makes a range from the notes played softly and loudly (medians, so
    /// one odd note doesn't spoil it).
    public static func range(soft: [Float], loud: [Float]) -> Range? {
        func median(_ v: [Float]) -> Float? {
            guard !v.isEmpty else { return nil }
            let s = v.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        guard let a = median(soft), let b = median(loud) else { return nil }
        return Range(soft: min(a, b), loud: max(a, b))
    }

    // MARK: Challenges

    public struct Target: Sendable, Equatable {
        public var notes: [Int]
        /// nil: part of a crescendo or diminuendo (judged by the trend).
        public var level: Level?
        public var beats: Double
        public init(_ notes: [Int], _ level: Level?, beats: Double = 1) { self.notes = notes; self.level = level; self.beats = beats }
    }

    public struct Challenge: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable { case findRange, markings, crescendo, diminuendo }
        public var id: String
        public var title: String
        public var symbol: String
        public var kind: Kind
        /// What the buddy says first.
        public var tip: String
        public var targets: [Target]
        public var story: String?
    }

    public static let challenges: [Challenge] = [
        Challenge(id: "dyn-range", title: "Find your soft and loud", symbol: "speaker.wave.1", kind: .findRange,
                  tip: "Play middle C three times as softly as you can, like a whisper. Then three times loud, like a giant!",
                  targets: [.init([60], .p), .init([60], .p), .init([60], .p), .init([60], .f), .init([60], .f), .init([60], .f)]),
        Challenge(id: "dyn-whisper-giant", title: "Whisper and Giant", symbol: "figure.wave", kind: .markings,
                  tip: "p means piano: soft. f means forte: loud. Follow the letters under the notes.",
                  targets: [.init([60], .p), .init([62], .p), .init([64], .p), .init([60], .f), .init([62], .f), .init([64], .f),
                            .init([67], .p, beats: 2), .init([67], .f, beats: 2)]),
        Challenge(id: "dyn-echo", title: "Echo in the canyon", symbol: "mountain.2", kind: .markings,
                  tip: "Shout a tune loud, then play it again soft, like an echo bouncing back.",
                  targets: [.init([67], .f), .init([64], .f), .init([67], .f, beats: 2),
                            .init([67], .p), .init([64], .p), .init([67], .p, beats: 2),
                            .init([65], .f), .init([62], .f), .init([65], .f, beats: 2),
                            .init([65], .p), .init([62], .p), .init([65], .p, beats: 2)]),
        Challenge(id: "dyn-cresc", title: "Getting louder", symbol: "chart.line.uptrend.xyaxis", kind: .crescendo,
                  tip: "Crescendo: start soft and get a little louder on every note, like footsteps coming closer.",
                  targets: [.init([60], nil), .init([62], nil), .init([64], nil), .init([65], nil), .init([67], nil, beats: 4)]),
        Challenge(id: "dyn-dim", title: "Getting softer", symbol: "chart.line.downtrend.xyaxis", kind: .diminuendo,
                  tip: "Diminuendo: start loud and get softer on every note, like a train going away.",
                  targets: [.init([67], nil), .init([65], nil), .init([64], nil), .init([62], nil), .init([60], nil, beats: 4)]),
        Challenge(id: "dyn-surprise", title: "The Surprise", symbol: "sparkles", kind: .markings,
                  tip: "Very soft, very soft… then a BIG loud chord. Don't warn anyone!",
                  targets: [.init([60], .pp), .init([60], .pp), .init([64], .pp), .init([64], .pp),
                            .init([67], .pp), .init([67], .pp), .init([64], .pp, beats: 2),
                            .init([60, 64, 67], .ff, beats: 4)],
                  story: "Haydn wrote a symphony that goes quiet, quiet, quiet… then BANG! People say he did it to wake up the audience. It's still called the Surprise Symphony."),
        Challenge(id: "dyn-ode", title: "Ode to Joy, loud and soft", symbol: "music.note", kind: .markings,
                  tip: "The first line is soft. The answer is loud and proud. The last bit goes soft again.",
                  targets: [64, 64, 65, 67].map { .init([$0], .p) } + [67, 65, 64, 62].map { .init([$0], .p) }
                      + [60, 60, 62, 64].map { .init([$0], .f) } + [.init([64], .f, beats: 1.5), .init([62], .p, beats: 0.5), .init([62], .p, beats: 2)]),
    ]

    public static func challenge(_ id: String) -> Challenge? { challenges.first { $0.id == id } }

    /// The challenge as music to show, with the markings written in.
    public static func lesson(_ c: Challenge) -> Lesson {
        var events: [LessonEvent] = []
        var beat = 0.0
        var last: String?
        for (i, t) in c.targets.enumerated() {
            var mark: String?
            switch c.kind {
            case .crescendo, .diminuendo:
                if i == 0 { mark = c.kind == .crescendo ? "p" : "f" }
                if i == 1 { mark = c.kind == .crescendo ? "cresc." : "dim." }
            default:
                if let l = t.level?.rawValue, l != last { mark = l; last = l }
            }
            events.append(LessonEvent(beat: beat, duration: t.beats, notes: t.notes, hand: .right, dynamic: mark))
            beat += t.beats
        }
        let total = (beat / 4).rounded(.up) * 4
        if total > beat { events.append(LessonEvent(beat: beat, duration: total - beat, notes: [], hand: .right)) }
        return Lesson(id: c.id, title: c.title, summary: c.tip, order: 0, tempo: 80, timeSignature: [4, 4],
                      keySignature: 0, hands: .right, events: events, kind: .practice, concept: nil)
    }

    // MARK: Judging

    public struct Judgement: Sendable, Equatable {
        /// Per note: right on the loud/soft side (or in the right trend).
        public var right: [Bool]
        public var stars: Int
        public var accuracy: Double
        public var line: String

        public init(right: [Bool], stars: Int, accuracy: Double, line: String) {
            self.right = right
            self.stars = stars
            self.accuracy = accuracy
            self.line = line
        }
    }

    /// Judges the levels (dB) the kid played, one per target.
    public static func judge(_ c: Challenge, levels: [Float], range: Range) -> Judgement {
        let n = min(levels.count, c.targets.count)
        var right: [Bool] = []
        switch c.kind {
        case .findRange:
            right = Array(repeating: true, count: n)
        case .markings:
            for i in 0..<n {
                right.append(c.targets[i].level.map { range.matches(levels[i], $0) } ?? true)
            }
        case .crescendo, .diminuendo:
            let up = c.kind == .crescendo
            let step = max(0.6, range.spread * 0.06)
            for i in 0..<n {
                if i == 0 { right.append(true); continue }
                let d = levels[i] - levels[i - 1]
                right.append(up ? d >= step : -d >= step)
            }
            // The whole journey must cover a good part of their range.
            if n >= 2 {
                let total = up ? levels[n - 1] - levels[0] : levels[0] - levels[n - 1]
                if total < range.spread * 0.4 { right[n - 1] = false }
            }
        }
        let accuracy = n == 0 ? 0 : Double(right.filter { $0 }.count) / Double(c.targets.count)
        let stars = accuracy >= 0.95 ? 3 : accuracy >= 0.75 ? 2 : accuracy >= 0.5 ? 1 : 0
        return Judgement(right: right, stars: stars, accuracy: accuracy, line: line(c, accuracy: accuracy, levels: levels, range: range))
    }

    static func line(_ c: Challenge, accuracy: Double, levels: [Float], range: Range) -> String {
        if accuracy >= 0.95 {
            return switch c.kind {
            case .crescendo: "That grew like thunder rolling in!"
            case .diminuendo: "It faded away like a train into the distance."
            default: "Your louds were loud and your softs were soft. That's real music!"
            }
        }
        switch c.kind {
        case .crescendo: return "Start softer so there's room to grow, and push a little more on each note."
        case .diminuendo: return "Start big, then let each note be a little lighter than the last."
        default:
            // What went wrong more often: softs too loud, or louds too soft?
            var softMiss = 0, loudMiss = 0
            for (t, db) in zip(c.targets, levels) {
                guard let l = t.level, !range.matches(db, l) else { continue }
                if l.isSoft { softMiss += 1 } else { loudMiss += 1 }
            }
            return softMiss >= loudMiss
                ? "Your soft notes need to be even softer. Barely touch the keys, like stroking a cat."
                : "Let the loud notes be really loud. Use the weight of your arm, not just your fingers."
        }
    }
}
