import Foundation
import PianoEar

/// One thing to play in wait mode: every note that starts on the same beat,
/// across both hands.
public struct LessonStep: Sendable, Equatable {
    public var beat: Double
    public var notes: Set<Int>
    /// Indexes into `Lesson.events` that start on this beat (rests excluded).
    public var eventIndexes: [Int]
}

/// Wait mode ("Learn"): the music stops at each note or chord and waits
/// until it is played correctly. No timing pressure.
///
/// Feed it the checker's verdicts; it says what to expect next and keeps
/// score. Pure logic, so it is tested without audio.
public struct WaitModeSession: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// The step was played correctly; move on.
        case advanced(from: Int)
        /// The last step was played correctly; the lesson is over.
        case finished
        /// The kid played something else. Stay on this step.
        case tryAgain(heard: Set<Int>)
        /// The verdict was not about the current step (stale); ignore it.
        case ignored
    }

    public let lesson: Lesson
    public let steps: [LessonStep]
    public private(set) var current = 0
    public private(set) var isFinished = false

    /// Steps played right without any wrong attempt first.
    public private(set) var cleanSteps = 0
    /// Wrong attempts across the lesson.
    public private(set) var wrongAttempts = 0
    private var currentHadMistake = false
    public let startedAt: Date
    public private(set) var finishedAt: Date?

    public init(lesson: Lesson, now: Date = Date()) {
        self.lesson = lesson
        self.steps = WaitModeSession.steps(for: lesson)
        self.startedAt = now
        if steps.isEmpty { isFinished = true }
    }

    /// Groups events by starting beat, skipping rests.
    public static func steps(for lesson: Lesson) -> [LessonStep] {
        var byBeat: [Double: LessonStep] = [:]
        for (i, e) in lesson.events.enumerated() where !e.isRest {
            var step = byBeat[e.beat] ?? LessonStep(beat: e.beat, notes: [], eventIndexes: [])
            step.notes.formUnion(e.notes)
            step.eventIndexes.append(i)
            byBeat[e.beat] = step
        }
        return byBeat.values.sorted { $0.beat < $1.beat }
    }

    /// What the checker should listen for now (empty when finished).
    public var expected: Set<Int> { isFinished ? [] : steps[current].notes }

    public var currentStep: LessonStep? { isFinished ? nil : steps[current] }

    public mutating func handle(_ verdict: Verdict, now: Date = Date()) -> Outcome {
        guard !isFinished, verdict.expected == steps[current].notes else { return .ignored }
        if verdict.isCorrect {
            if !currentHadMistake { cleanSteps += 1 }
            currentHadMistake = false
            let from = current
            if current + 1 >= steps.count {
                isFinished = true
                finishedAt = now
                return .finished
            }
            current += 1
            return .advanced(from: from)
        }
        // Partial chords (some notes missing, nothing wrong) are not a
        // mistake yet: the kid may still be finding the keys.
        guard !verdict.wrong.isEmpty else { return .ignored }
        wrongAttempts += 1
        currentHadMistake = true
        return .tryAgain(heard: verdict.wrong)
    }

    /// Back to the first step.
    public mutating func restart(now: Date = Date()) {
        self = WaitModeSession(lesson: lesson, now: now)
    }

    /// Share of steps played right first time.
    public var accuracy: Double {
        steps.isEmpty ? 1 : Double(cleanSteps) / Double(steps.count)
    }

    /// 0 to 3 stars: finishing earns one, 75% first-time accuracy two, 90% three.
    public var stars: Int {
        guard isFinished else { return 0 }
        if accuracy >= 0.9 { return 3 }
        if accuracy >= 0.75 { return 2 }
        return 1
    }
}
