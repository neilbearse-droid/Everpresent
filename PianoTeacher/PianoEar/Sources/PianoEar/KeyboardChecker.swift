import Foundation

/// The checker for a MIDI keyboard (a digital piano plugged in by USB or
/// Bluetooth). A keyboard says exactly which keys went down, so there is no
/// guessing: the same questions as `ExpectationChecker`, answered exactly.
///
/// - All expected keys down within the gather window: a correct verdict, at
///   most one per `expect` call.
/// - A burst of keys that ends (window passed, checked by `tick`) without
///   them: an incorrect verdict naming what was played, so the app can say
///   "I heard F".
public struct KeyboardChecker: Sendable {
    /// Keys of a chord count as together if they all go down within this.
    /// A little longer than the microphone's: no audio to smear, but
    /// small hands spread chords.
    public var gatherWindow: TimeInterval

    public private(set) var expected: Set<Int> = []
    private var decided = false
    /// The current burst: each key's first strike time.
    private var burst: [Int: TimeInterval] = [:]
    private var burstStart: TimeInterval?
    private var burstLevel: Float = 0

    public init(gatherWindow: TimeInterval = 0.18) {
        self.gatherWindow = gatherWindow
    }

    /// Notes the lesson expects next. `[]` judges nothing.
    public mutating func expect(_ notes: Set<Int>) {
        expected = notes
        decided = false
        burst = [:]
        burstStart = nil
        burstLevel = 0
    }

    /// How loud a key press was, from its velocity (1...127), in the same
    /// "dB above the floor" units as the microphone, so Loud & Soft works.
    public static func levelDB(velocity: Int) -> Float {
        Float(max(1, min(127, velocity))) / 127 * 40
    }

    /// A key went down. Returns a verdict when this completes the expected
    /// notes.
    public mutating func noteOn(_ midi: Int, velocity: Int, at time: TimeInterval) -> (Verdict, PeakMeter.Reading)? {
        guard !expected.isEmpty, !decided else { return nil }
        if let start = burstStart, time - start > gatherWindow {
            // A new burst: the last one has run out of time.
            burst = [:]; burstStart = nil; burstLevel = 0
        }
        if burstStart == nil { burstStart = time }
        if burst[midi] == nil { burst[midi] = time }
        burstLevel = max(burstLevel, Self.levelDB(velocity: velocity))
        let struck = Set(burst.keys)
        guard expected.isSubset(of: struck) else { return nil }
        decided = true
        let onset = burst.filter { expected.contains($0.key) }.map(\.value).min() ?? time
        let verdict = Verdict(expected: expected, matched: expected, missing: [],
                              wrong: struck.subtracting(expected), onsetTime: onset, decidedAt: time)
        return (verdict, PeakMeter.Reading(keys: expected, peakDB: burstLevel, onsetTime: onset))
    }

    /// Call often (every 50 ms or so). Ends a burst that didn't make the
    /// expected notes and reports what was played instead.
    public mutating func tick(now: TimeInterval) -> Verdict? {
        guard !expected.isEmpty, !decided, let start = burstStart, now - start > gatherWindow else { return nil }
        let struck = Set(burst.keys)
        let matched = struck.intersection(expected)
        let verdict = Verdict(expected: expected, matched: matched, missing: expected.subtracting(matched),
                              wrong: struck.subtracting(expected), onsetTime: start, decidedAt: now)
        burst = [:]; burstStart = nil; burstLevel = 0
        return verdict
    }
}
