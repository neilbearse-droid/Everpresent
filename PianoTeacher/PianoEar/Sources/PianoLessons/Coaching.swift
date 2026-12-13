import Foundation

// How Pip judges the newer challenge types and what it says. Pure logic.

/// Judges a rhythm echo: does the kid's tapping keep the shape of Pip's
/// rhythm? Only the relative timing matters: a kid who echoes a little
/// slower or faster than Pip, but steadily, gets full marks. That is how a
/// teacher listens to a clapped echo.
public enum RhythmJudge {
    public enum Grade: Sendable, Equatable {
        /// Every tap close to where it belongs.
        case great
        /// The shape is right but a tap or two wandered.
        case good
        /// Not the same rhythm yet.
        case tryAgain
    }

    public struct Result: Sendable, Equatable {
        public var grade: Grade
        /// Per tap: how far off, as a share of a beat (signed: + is late).
        public var errors: [Double]
        /// The kid's speed relative to Pip's (1 = same, 1.2 = 20% slower).
        public var stretch: Double
        /// The tap furthest off, if any were noticeably off.
        public var worstTap: Int?
        public var rushed: Bool
        public var dragged: Bool
    }

    /// - Parameters:
    ///   - taps: onset times in seconds (any origin), in order.
    ///   - pattern: where they should fall, in beats from the first.
    ///   - secondsPerBeat: Pip's demo speed.
    public static func judge(taps: [Double], pattern: [Double], secondsPerBeat: Double) -> Result {
        guard taps.count == pattern.count, taps.count >= 2, let t0 = taps.first,
              let span = pattern.last, span > 0 else {
            return Result(grade: .tryAgain, errors: [], stretch: 1, worstTap: nil, rushed: false, dragged: false)
        }
        // Kid's times relative to the first tap, in Pip's beats.
        let kid = taps.map { ($0 - t0) / secondsPerBeat }
        // Best overall stretch (least squares through the origin), limited
        // so a completely different rhythm cannot be "stretched" to fit.
        let num = zip(kid, pattern).reduce(0) { $0 + $1.0 * $1.1 }
        let den = pattern.reduce(0) { $0 + $1 * $1 }
        let stretch = min(1.5, max(0.67, den > 0 ? num / den : 1))
        let errors = zip(kid, pattern).map { $0.0 / stretch - $0.1 }
        let worst = errors.enumerated().max { abs($0.element) < abs($1.element) }
        let maxError = abs(worst?.element ?? 0)
        // Great: every tap within a fifth of a beat. Good: one tap may be
        // off by up to a third of a beat. Anything more is another rhythm.
        let offTaps = errors.filter { abs($0) > 0.2 }.count
        let grade: Grade = maxError <= 0.2 ? .great : (maxError <= 0.33 && offTaps <= 1 ? .good : .tryAgain)
        // Rushing / dragging: taps drifting steadily early or late.
        let late = errors.dropFirst().filter { $0 > 0.15 }.count
        let early = errors.dropFirst().filter { $0 < -0.15 }.count
        return Result(grade: grade, errors: errors, stretch: stretch,
                      worstTap: maxError > 0.2 ? worst?.offset : nil,
                      rushed: early > late && early >= 2, dragged: late > early && late >= 2)
    }
}

/// Judges an improvised answer. There is no wrong answer: it counts once
/// the kid has played a few notes and come home.
public enum ImprovJudge {
    public static let minimumNotes = 4

    /// - Parameters:
    ///   - notes: the notes heard since Pip finished the question, in order.
    ///   - home: the note to end on (any octave counts).
    public static func isComplete(_ notes: [Int], home: Int) -> Bool {
        guard notes.count >= minimumNotes, let last = notes.last else { return false }
        return (last - home) % 12 == 0
    }

    /// What Pip says about the answer.
    public static func comment(_ notes: [Int], home: Int, allowed: [Int]) -> String {
        let used = Set(notes).count
        let inPosition = notes.filter { allowed.contains($0) }.count
        if used >= 4 { return "Ooh, you used \(used) different notes. That's a real tune!" }
        if notes.count >= 8 { return "A long answer! Great storytelling." }
        if inPosition == notes.count { return "Lovely answer, and you came home perfectly." }
        return "That's your own music. Brilliant!"
    }
}

/// Counts mistakes per step so Pip can spot the tricky bit (spot practice:
/// fix the exact place, not the whole piece).
public struct TroubleSpots: Sendable {
    public private(set) var missesByStep: [Int: Int] = [:]
    public init() {}

    public mutating func miss(at step: Int) { missesByStep[step, default: 0] += 1 }

    /// The step that went wrong most, if it went wrong at least `threshold` times.
    public func worst(threshold: Int = 2) -> Int? {
        guard let (step, count) = missesByStep.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }),
              count >= threshold else { return nil }
        return step
    }
}

/// What Pip says. Praise names what the kid did (process, not talent), and
/// corrections name one thing to fix.
public enum Coach {
    public static func rhythm(_ r: RhythmJudge.Result, n: Int) -> String {
        switch r.grade {
        case .great:
            return TeacherLines.pick(["Your beat was rock steady!", "Spot-on rhythm. You felt the pulse!",
                                      "That's exactly my rhythm!"], n)
        case .good:
            if r.rushed { return "Good rhythm! You hurried a little at the end. Feel the beat." }
            if r.dragged { return "Good rhythm! It slowed down a bit. Keep the beat moving." }
            return "Nearly perfect rhythm. One tap wandered a little."
        case .tryAgain:
            if r.rushed { return "Whoa, speedy! Let's try that again a bit calmer." }
            if r.dragged { return "Not quite. Keep the taps moving like a clock." }
            return "Not quite my rhythm. Listen once more and try again."
        }
    }

    /// After a challenge that took a few tries.
    public static let persistence = [
        "You stuck with it. That's how pianists get good!",
        "Tricky bit, and you cracked it.",
        "See? Slow and careful wins.",
        "That's the hard part done!",
    ]

    /// Spot practice introduction.
    public static func spotIntro(repeats: Int) -> String {
        "Good teachers zoom in on the tricky bit. Let's play just this part \(repeats) times."
    }

    public static func spotProgress(done: Int, of total: Int) -> String {
        done >= total ? "That bit is yours now!" : "That's \(done)! \(total - done) more."
    }
}
