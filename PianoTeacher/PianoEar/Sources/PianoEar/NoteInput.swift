import Foundation

/// A note the input heard being struck.
public struct NoteEvent: Sendable, Equatable {
    /// MIDI note number (middle C = 60).
    public var midi: Int
    /// When the key was struck, in seconds on the source's clock.
    public var onsetTime: TimeInterval
    /// 0...1. A MIDI keyboard reports 1; the microphone scales with how far
    /// the note stands above the noise floor.
    public var confidence: Double
    /// How loud the strike was: dB above the key's noise floor. Compare
    /// strikes with each other (loud and soft), not with a fixed scale.
    public var levelDB: Float

    public init(midi: Int, onsetTime: TimeInterval, confidence: Double, levelDB: Float = 0) {
        self.midi = midi
        self.onsetTime = onsetTime
        self.confidence = confidence
        self.levelDB = levelDB
    }
}

/// Anything that can report struck notes: the microphone in v1, a MIDI
/// keyboard later.
public protocol NoteInputSource: AnyObject, Sendable {
    /// Struck notes, in order. One stream per source; finishes on `stop()`.
    var noteEvents: AsyncStream<NoteEvent> { get }
    func start() throws
    func stop()
}

/// Converts strike frames into note events (used for free play).
public enum NoteEventMapper {
    public static func events(from sf: StrikeFrame, config: EarConfig = .default) -> [NoteEvent] {
        sf.strikes.map { s in
            let margin = Double(s.aboveFloorDB) - config.presenceDB
            return NoteEvent(midi: s.midi,
                             onsetTime: s.time - config.onsetLatencyCompensationSeconds,
                             confidence: min(1, max(0, 0.5 + margin / 30)),
                             levelDB: s.aboveFloorDB)
        }
    }
}
