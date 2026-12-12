import Foundation

/// Per-key salience of the room when nobody is playing, in dB.
public struct NoiseFloor: Sendable, Codable, Equatable {
    public var keyDB: [Float]

    public init(keyDB: [Float]) {
        precondition(keyDB.count == Piano.keyCount)
        self.keyDB = keyDB
    }

    public func db(_ midi: Int) -> Float { keyDB[Piano.index(midi)] }

    /// Measures silent frames. Per key, the floor is a high percentile of the
    /// salience seen in silence (noise makes salience flicker, so the mean
    /// would sit well below the noise's own peaks) plus a margin.
    public static func measure(from frames: [AnalysisFrame],
                               percentile: Double = EarConfig.default.floorPercentile,
                               marginDB: Double = EarConfig.default.floorMarginDB) -> NoiseFloor? {
        guard !frames.isEmpty else { return nil }
        var result = [Float](repeating: AnalysisFrame.silenceDB, count: Piano.keyCount)
        let position = min(max(Double(frames.count - 1) * percentile, 0), Double(frames.count - 1))
        let rank = position.isFinite ? Int(position) : frames.count - 1   // position is clamped above
        for k in 0..<Piano.keyCount {
            let values = frames.map { $0.salienceDB[k] }.sorted()
            result[k] = values[rank] + Float(marginDB)
        }
        return NoiseFloor(keyDB: result)
    }
}
