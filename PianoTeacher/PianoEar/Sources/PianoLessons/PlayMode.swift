import Foundation
import PianoEar

/// Timing rules for Play mode. All in seconds.
///
/// Tuned on a real recording of a beginner (Dec 2026): kids rush, drifting
/// up to half a second ahead within a few bars. The old fixed ±150 ms window
/// threw those right notes away ("Wait for it…", then Missed), which felt
/// like the ear had stopped working. Now a right note counts (early or
/// late) for most of the gap to its neighbours, and "on time" grows with
/// slower tempos.
public struct PlayTiming: Sendable, Equatable {
    /// The smallest counting window either side of a beat.
    public var window: Double = 0.15
    /// "On time" is within this many seconds of the beat…
    public var onTime: Double = 0.1
    /// …or this share of a beat, whichever is wider (so 50% speed is kinder).
    public var onTimeBeats: Double = 0.15
    /// A right note this share of the gap to the previous note early still
    /// counts (as early). Further ahead than that: "Wait for it".
    public var earlyShare: Double = 0.75
    /// A note counts (as late) until this share of the gap to the next note
    /// has passed. After that it is missed and the next note is listened for.
    public var lateShare: Double = 0.5
    /// Average offset over the last few notes beyond which Pip says "you're
    /// rushing" or "catch up".
    public var driftWarning: Double = 0.12
    /// The ear decides a note ~0.15 s after it sounds (it listens a moment
    /// longer to tell a piano from a voice). A step stays open this much
    /// longer, so a late-but-counting note isn't marked missed before its
    /// verdict arrives. Judging still uses the note's real onset time.
    public var verdictGrace: Double = 0.2
    /// Bars of count-in before the first note.
    public var countInBars: Int = 1

    public init() {}
    public static let `default` = PlayTiming()
}

/// How one step went in Play mode.
public enum Judgement: String, Sendable, Equatable, CaseIterable {
    case onTime, early, late, missed

    /// Points towards the score: on time earns full marks.
    public var points: Double {
        switch self {
        case .onTime: 1
        case .early, .late: 0.7
        case .missed: 0
        }
    }
}

/// Play mode ("timed"): the notes scroll towards a hit line at a set tempo
/// and each step is judged on time, early, late or missed.
///
/// The session runs on a song clock: 0 is the moment the count-in starts.
/// The caller turns verdict onset times into song time (subtracting the
/// measured latency) and calls `tick` often so passed notes become misses.
/// Pure logic, tested without audio.
public struct PlayModeSession: Sendable {
    public enum Event: Sendable, Equatable {
        /// A step was played; listen for the next one.
        case judged(step: Int, Judgement)
        /// The right notes, but more than the window before their beat. Not
        /// counted: listen again for the same step.
        case tooEarly(step: Int)
        /// Clearly wrong notes. Noted (not blocking): listen again.
        case wrong(heard: Set<Int>)
        /// Stale or partial verdict: nothing to do.
        case ignored
    }

    public let lesson: Lesson
    public let steps: [LessonStep]
    public let timing: PlayTiming
    /// 1 = the lesson's tempo; 0.5 and 0.75 for practice speeds.
    public let tempoScale: Double
    public let secondsPerBeat: Double
    /// Seconds of count-in before beat 0.
    public let leadIn: Double

    public private(set) var judgements: [Judgement?]
    /// The first step not yet judged.
    public private(set) var next = 0
    public private(set) var wrongNotes = 0
    /// Seconds each judged step landed from its beat (negative = early).
    public private(set) var offsets: [Double?]

    /// Whether the kid is drifting ahead of or behind the beat.
    public enum Drift: Sendable, Equatable { case steady, rushing, dragging }

    public init(lesson: Lesson, tempoScale: Double = 1, timing: PlayTiming = .default) {
        self.lesson = lesson
        self.steps = WaitModeSession.steps(for: lesson)
        self.timing = timing
        self.tempoScale = tempoScale
        self.secondsPerBeat = 60 / (lesson.tempo * tempoScale)
        self.leadIn = Double(timing.countInBars) * lesson.beatsPerBar * secondsPerBeat
        self.judgements = Array(repeating: nil, count: steps.count)
        self.offsets = Array(repeating: nil, count: steps.count)
    }

    // MARK: Windows

    /// Seconds from the step before (or one beat for the first step).
    private func gapBefore(_ step: Int) -> Double {
        step == 0 ? secondsPerBeat : time(ofStep: step) - time(ofStep: step - 1)
    }
    /// Seconds to the step after (or one beat for the last step).
    private func gapAfter(_ step: Int) -> Double {
        step + 1 >= steps.count ? secondsPerBeat : time(ofStep: step + 1) - time(ofStep: step)
    }
    /// How early a right note can be and still count.
    public func earlyLimit(_ step: Int) -> Double { max(timing.window, timing.earlyShare * gapBefore(step)) }
    /// How late a right note can be and still count.
    public func lateLimit(_ step: Int) -> Double { max(timing.window, timing.lateShare * gapAfter(step)) }
    /// Within this of the beat is "on time".
    public var onTimeLimit: Double { max(timing.onTime, timing.onTimeBeats * secondsPerBeat) }

    /// Rushing or dragging, from the last three judged notes.
    public var drift: Drift {
        let recent = offsets.prefix(next).compactMap { $0 }.suffix(3)
        guard recent.count == 3 else { return .steady }
        let mean = recent.reduce(0, +) / 3
        if mean < -timing.driftWarning { return .rushing }
        if mean > timing.driftWarning { return .dragging }
        return .steady
    }

    /// Over the whole run: did the kid mostly rush or drag?
    public var overallDrift: Drift {
        let all = offsets.compactMap { $0 }
        guard all.count >= 3 else { return .steady }
        let mean = all.reduce(0, +) / Double(all.count)
        if mean < -timing.driftWarning { return .rushing }
        if mean > timing.driftWarning { return .dragging }
        return .steady
    }

    // MARK: Clock

    /// Song time at which `step` should sound.
    public func time(ofStep step: Int) -> Double { time(atBeat: steps[step].beat) }
    public func time(atBeat beat: Double) -> Double { leadIn + beat * secondsPerBeat }
    /// The beat at song time `t` (negative during the count-in).
    public func beat(at t: Double) -> Double { (t - leadIn) / secondsPerBeat }
    /// When the music is over (the last note's length plus a short tail).
    public var duration: Double { time(atBeat: lesson.lengthInBeats) + 0.5 }

    // MARK: Flow

    public var isFinished: Bool { next >= steps.count }
    /// What the checker should listen for now (empty when finished).
    public var expected: Set<Int> { isFinished ? [] : steps[next].notes }

    /// A verdict whose onset is at song time `onset`.
    public mutating func handle(_ verdict: Verdict, onset: Double) -> Event {
        guard !isFinished, verdict.expected == steps[next].notes else { return .ignored }
        guard verdict.isCorrect else {
            guard !verdict.wrong.isEmpty else { return .ignored }
            wrongNotes += 1
            return .wrong(heard: verdict.wrong)
        }
        let dt = onset - time(ofStep: next)
        if dt < -earlyLimit(next) { return .tooEarly(step: next) }
        let judgement: Judgement
        if dt > lateLimit(next) { judgement = .missed }
        else if abs(dt) <= onTimeLimit { judgement = .onTime }
        else { judgement = dt < 0 ? .early : .late }
        judgements[next] = judgement
        if judgement != .missed { offsets[next] = dt }
        next += 1
        return .judged(step: next - 1, judgement)
    }

    /// Marks every step whose window has closed by song time `now` as
    /// missed. Returns the steps it marked; if any, listen for the next.
    public mutating func tick(_ now: Double) -> [Int] {
        var missed: [Int] = []
        while !isFinished && now > time(ofStep: next) + lateLimit(next) + timing.verdictGrace {
            judgements[next] = .missed
            missed.append(next)
            next += 1
        }
        return missed
    }

    // MARK: Score

    public func count(_ j: Judgement) -> Int { judgements.filter { $0 == j }.count }

    /// 0...1: on time earns a full point per step, early or late 0.7.
    public var score: Double {
        guard !steps.isEmpty else { return 1 }
        return judgements.reduce(0) { $0 + ($1?.points ?? 0) } / Double(steps.count)
    }

    /// Share of steps hit at all (on time, early or late).
    public var accuracy: Double {
        guard !steps.isEmpty else { return 1 }
        return Double(steps.count - count(.missed) - judgements.filter { $0 == nil }.count) / Double(steps.count)
    }

    /// 0 to 3 stars once finished: score 50% earns one, 75% two, 90% three.
    public var stars: Int {
        guard isFinished else { return 0 }
        if score >= 0.9 { return 3 }
        if score >= 0.75 { return 2 }
        if score >= 0.5 { return 1 }
        return 0
    }
}

/// Measures the delay between a key being struck and the app hearing it,
/// from a tap-along: the kid plays one note on each of a series of beats.
public enum LatencyEstimator {
    /// The typical offset (onset minus nearest beat), or nil if fewer than
    /// `minimumTaps` taps landed within `maxOffset` of a beat. The median
    /// ignores the odd stray tap.
    public static func estimate(onsets: [Double], beats: [Double], maxOffset: Double = 0.35, minimumTaps: Int = 4) -> Double? {
        guard !beats.isEmpty else { return nil }
        var offsets: [Double] = []
        for t in onsets {
            let nearest = beats.min { abs($0 - t) < abs($1 - t) }!
            let d = t - nearest
            if abs(d) <= maxOffset { offsets.append(d) }
        }
        guard offsets.count >= minimumTaps else { return nil }
        offsets.sort()
        let mid = offsets.count / 2
        return offsets.count % 2 == 1 ? offsets[mid] : (offsets[mid - 1] + offsets[mid]) / 2
    }
}
