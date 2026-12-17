import Foundation

// Skills check: "play me something" placement for a kid who can already
// play a bit.
//
// A ladder of short checkpoints, one per skill the course teaches, in the
// course's own order. The kid climbs until a checkpoint beats them twice,
// and starts in the unit after the last one they proved. A few units have
// no rung of their own (Motifs, the Pop Studio, 6/8): a kid who proves a
// later skill skips them too, and can open them from the path any time. Every checkpoint is a
// tiny lesson the ear already knows how to check (wait mode), with no
// helpers on screen: reading the music is part of the test. Rhythm
// checkpoints also look at the gaps between notes, at whatever speed the
// kid chooses.

public enum Placement {

    /// One rung of the ladder.
    public struct Checkpoint: Sendable, Identifiable, Equatable {
        public var id: String
        /// What the buddy asks for ("Play middle C, then D and E").
        public var ask: String
        /// The skill, in a few words ("Finding notes").
        public var skill: String
        /// The course unit this proves (by title). Passing skips it.
        public var unitTitle: String
        public var lesson: Lesson
        /// Judge the gaps between notes too.
        public var rhythmic: Bool
    }

    /// How one try at a checkpoint went.
    public struct Attempt: Sendable, Equatable {
        public var finished: Bool
        public var wrongAttempts: Int
        public var seconds: Double
        /// When each step was played right (seconds from the start), for rhythm.
        public var stepTimes: [Double]

        public init(finished: Bool, wrongAttempts: Int, seconds: Double, stepTimes: [Double] = []) {
            self.finished = finished; self.wrongAttempts = wrongAttempts
            self.seconds = seconds; self.stepTimes = stepTimes
        }
    }

    /// Where a kid starts, once the check is done (or skipped).
    public struct Result: Codable, Sendable, Equatable {
        /// The first lesson they should play. Everything before it is skipped.
        public var startLessonID: String
        /// Checkpoints passed.
        public var passed: Int
        public var date: Date

        public init(startLessonID: String, passed: Int, date: Date) {
            self.startLessonID = startLessonID; self.passed = passed; self.date = date
        }

        /// Course lessons before the start: open, and counted as known.
        public var skipped: Set<String> {
            let ids = Course.units.flatMap(\.lessonIDs)
            guard let i = ids.firstIndex(of: startLessonID) else { return [] }
            return Set(ids[..<i])
        }

        public var unit: CourseUnit? { Course.unit(containing: startLessonID) }

        /// The exam level the start belongs to (Pop Studio sits inside Level 1).
        public var level: ExamLevel {
            guard let stage = unit?.stage else { return .prepA }
            var found = ExamLevel.prepA
            for name in Course.stages.map(\.name) {
                if let l = ExamLevel.allCases.first(where: { $0.stageNames.contains(name) }) { found = l }
                if name == stage { break }
            }
            return found
        }

        /// Studio records standing in for what the check proved: the skipped
        /// lessons count as learned, and the levels below as passed. Never
        /// saved, never worth XP: they only steer the Studio's plan.
        public func studioRecords() -> [PlayRecord] {
            // Dated long ago, so this week's homework (worked out from what
            // was done before the week began) already sees them.
            var out = skipped.map { PlayRecord(lessonID: $0, date: .distantPast, stars: 1, mode: "placed") }
            for l in ExamLevel.allCases where l < level {
                out.append(PlayRecord(lessonID: MockExam.id(l), date: .distantPast, mode: "placed", score: 60))
            }
            return out
        }
    }

    // MARK: The ladder

    public static let checkpoints: [Checkpoint] = [
        rung("keys", "Play middle C, then D, then E.", "Finding the keys", "Meet the Keyboard",
             notes: [60, 62, 64], fingers: [1, 2, 3]),
        rung("five", "Play this five-finger tune.", "Five-finger playing", "Fingers and Beat",
             notes: [60, 62, 64, 65, 67, 65, 64, 62, 60], fingers: [1, 2, 3, 4, 5, 4, 3, 2, 1]),
        rung("treble", "Read these notes on the treble staff and play them.", "Reading the treble clef", "Reading Music",
             notes: [64, 67, 71, 74, 69, 65, 72]),
        rung("bass", "Now the bass clef, with your left hand.", "Reading the bass clef", "The Left Hand",
             notes: [48, 55, 52, 53, 50, 47], hand: .left),
        Checkpoint(id: "rhythm", ask: "Play it in rhythm: quick notes are quick, long notes are long.",
                   skill: "Eighth notes and rhythm", unitTitle: "Rhythm Grows",
                   lesson: tune("rhythm", [(64, 1), (62, 1), (60, 2), (64, 1), (62, 1), (60, 2),
                                           (60, 0.5), (60, 0.5), (60, 0.5), (60, 0.5), (62, 0.5), (62, 0.5), (62, 0.5), (62, 0.5),
                                           (64, 1), (62, 1), (60, 2)]),
                   rhythmic: true),
        Checkpoint(id: "waltz", ask: "A waltz in 3/4. Hold the long notes for all three beats.",
                   skill: "Three beats in a bar", unitTitle: "Three Beats",
                   lesson: tune("waltz", [(60, 1), (64, 1), (67, 1), (72, 3), (71, 1), (67, 1), (64, 1), (60, 3)], three: true),
                   rhythmic: true),
        Checkpoint(id: "together", ask: "Both hands at once: play each pair together.",
                   skill: "Hands together", unitTitle: "Hands Together",
                   lesson: chords("together", [[48, 60], [55, 64], [53, 65], [48, 67]], both: true),
                   rhythmic: false),
        Checkpoint(id: "intervals", ask: "Two notes at once with your right hand.",
                   skill: "Intervals", unitTitle: "Intervals",
                   lesson: chords("intervals", [[60, 64], [60, 67], [62, 65], [64, 69]]),
                   rhythmic: false),
        rung("sharps", "Watch for the sharps: they're the black keys.", "Sharps and black keys", "Sharps and Flats",
             notes: [67, 66, 64, 61, 62, 68, 69]),
        Checkpoint(id: "chords", ask: "Three-note chords. Play all three notes together.",
                   skill: "Chords", unitTitle: "First Chords",
                   lesson: chords("chords", [[60, 64, 67], [60, 65, 69], [59, 62, 67], [60, 64, 67]]),
                   rhythmic: false),
        rung("keysig", "G major: the key signature makes every F an F sharp.", "Key signatures", "Key Signatures",
             notes: [67, 69, 71, 72, 74, 72, 71, 69, 67, 66, 67], key: 1),
        Checkpoint(id: "dotted", ask: "Dotted rhythms: long-short, long-short.",
                   skill: "Dotted rhythms", unitTitle: "Dotted Rhythms",
                   lesson: tune("dotted", [(64, 1.5), (62, 0.5), (60, 2), (64, 1.5), (65, 0.5), (67, 2),
                                           (67, 1.5), (65, 0.5), (64, 1), (62, 1), (60, 4)]),
                   rhythmic: true),
        rung("scale", "The C major scale, up and down. Thumb under!", "Scales", "Scales",
             notes: [60, 62, 64, 65, 67, 69, 71, 72, 71, 69, 67, 65, 64, 62, 60],
             fingers: [1, 2, 3, 1, 2, 3, 4, 5, 4, 3, 2, 1, 3, 2, 1]),
        rung("arpeggio", "A C major arpeggio over two octaves, and back down.", "Arpeggios", "Arpeggios",
             notes: [60, 64, 67, 72, 76, 79, 84, 79, 76, 72, 67, 64, 60]),
        rung("minor", "Last one: A harmonic minor, with its G sharp.", "Minor keys", "Minor Keys",
             notes: [69, 71, 72, 74, 76, 77, 80, 81, 80, 77, 76, 74, 72, 71, 69]),
    ]

    // MARK: Judging

    /// Did a try prove the skill? Generous: a slip or two is fine, and so is
    /// slow, careful reading. Rhythm rungs also need the long and short
    /// notes to sound long and short.
    public static func passes(_ cp: Checkpoint, _ a: Attempt) -> Bool {
        let steps = WaitModeSession.steps(for: cp.lesson)
        guard a.finished, !steps.isEmpty else { return false }
        let slips = max(1, steps.count / 5)
        guard a.wrongAttempts <= slips else { return false }
        guard a.seconds <= timeLimit(cp) else { return false }
        if cp.rhythmic { return rhythmOK(steps.map(\.beat), times: a.stepTimes, end: cp.lesson.lengthInBeats) }
        return true
    }

    /// Seconds allowed: about 3 per step, plus time to read.
    public static func timeLimit(_ cp: Checkpoint) -> Double {
        Double(WaitModeSession.steps(for: cp.lesson).count) * 3 + 10
    }

    /// Do the gaps between notes match the written lengths, at whatever
    /// tempo the kid chose? The beat is found from the median gap, then
    /// each gap must be within 40% (and the long/short pattern clear).
    public static func rhythmOK(_ beats: [Double], times: [Double], end: Double) -> Bool {
        guard beats.count >= 3, times.count == beats.count else { return false }
        var expected: [Double] = []
        var played: [Double] = []
        for i in 1..<beats.count {
            expected.append(beats[i] - beats[i - 1])
            played.append(times[i] - times[i - 1])
        }
        let ratios = zip(played, expected).map { $0 / $1 }.sorted()
        let secondsPerBeat = ratios[ratios.count / 2]
        guard secondsPerBeat > 0.15, secondsPerBeat < 2.5 else { return false }
        var misses = 0
        for (p, e) in zip(played, expected) {
            let r = p / (e * secondsPerBeat)
            if r < 0.6 || r > 1.4 { misses += 1 }
        }
        return misses <= max(1, expected.count / 8)
    }

    /// Where a kid starts after passing the first `passed` checkpoints in a
    /// row: the unit after the last one they proved.
    public static func result(passed: Int, date: Date = Date()) -> Result {
        let units = Course.units
        var start = 0
        for cp in checkpoints.prefix(passed) {
            if let i = units.firstIndex(where: { $0.title == cp.unitTitle }) { start = max(start, i + 1) }
        }
        let id = start < units.count ? units[start].lessonIDs.first : units.last?.lessonIDs.last
        return Result(startLessonID: id ?? LessonLibrary.all.first?.id ?? "", passed: passed, date: date)
    }

    /// A brand new pianist: start at the very beginning.
    public static func beginner(date: Date = Date()) -> Result { result(passed: 0, date: date) }

    // MARK: Building the rungs

    static func rung(_ id: String, _ ask: String, _ skill: String, _ unit: String, notes: [Int],
                     hand: Hand = .right, fingers: [Int]? = nil, key: Int = 0) -> Checkpoint {
        let events = notes.enumerated().map { i, n in
            LessonEvent(beat: Double(i), duration: 1, notes: [n], hand: hand,
                        fingers: fingers.flatMap { i < $0.count ? [$0[i]] : nil })
        }
        return Checkpoint(id: id, ask: ask, skill: skill, unitTitle: unit,
                          lesson: make(id, events, hand: hand, key: key), rhythmic: false)
    }

    static func tune(_ id: String, _ notes: [(Int, Double)], three: Bool = false) -> Lesson {
        var beat = 0.0
        var events: [LessonEvent] = []
        for (n, d) in notes {
            events.append(LessonEvent(beat: beat, duration: d, notes: [n], hand: .right))
            beat += d
        }
        return make(id, events, hand: .right, three: three)
    }

    static func chords(_ id: String, _ groups: [[Int]], both: Bool = false) -> Lesson {
        var events: [LessonEvent] = []
        for (i, g) in groups.enumerated() {
            if both {
                events.append(LessonEvent(beat: Double(i * 2), duration: 2, notes: g.filter { $0 < 60 }, hand: .left))
                events.append(LessonEvent(beat: Double(i * 2), duration: 2, notes: g.filter { $0 >= 60 }, hand: .right))
            } else {
                events.append(LessonEvent(beat: Double(i * 2), duration: 2, notes: g, hand: .right))
            }
        }
        return make(id, events, hand: both ? .both : .right)
    }

    static func make(_ id: String, _ events: [LessonEvent], hand: Hand, key: Int = 0, three: Bool = false) -> Lesson {
        Lesson(id: "placement-\(id)", title: "Skills check", summary: "Show me what you can play.",
               order: 9900, tempo: 80, timeSignature: three ? [3, 4] : [4, 4], keySignature: key,
               hands: hand, events: events, kind: .practice, concept: nil)
    }
}
