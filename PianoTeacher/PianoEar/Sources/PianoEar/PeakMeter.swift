import Foundation

/// How loud a struck note got: after the checker hears the expected notes,
/// it watches those keys for a short window and reports the highest level
/// (dB above each key's noise floor). The verdict itself comes at the very
/// start of the attack, before the sound peaks, so it can't say this.
public struct PeakMeter: Sendable {
    public struct Reading: Sendable, Equatable {
        public var keys: Set<Int>
        public var peakDB: Float
        public var onsetTime: TimeInterval
    }

    public var windowFrames: Int
    private var keys: Set<Int> = []
    private var onset: TimeInterval = 0
    private var left = 0
    private var peak: Float = -200

    public init(windowFrames: Int = 10) { self.windowFrames = windowFrames }

    public var isWatching: Bool { left > 0 }

    /// Starts watching `keys` (a new start ends any watch in progress).
    public mutating func start(keys: Set<Int>, onsetTime: TimeInterval) {
        self.keys = keys
        onset = onsetTime
        left = windowFrames
        peak = -200
    }

    /// Feed every frame. Returns the reading when the window closes.
    public mutating func process(_ sf: StrikeFrame) -> Reading? {
        guard left > 0, sf.isReady else { return nil }
        for m in keys where (Piano.lowestKey..<Piano.lowestKey + 88).contains(m) { peak = max(peak, sf.aboveFloorDB[Piano.index(m)]) }
        left -= 1
        return left == 0 ? Reading(keys: keys, peakDB: peak, onsetTime: onset) : nil
    }
}
