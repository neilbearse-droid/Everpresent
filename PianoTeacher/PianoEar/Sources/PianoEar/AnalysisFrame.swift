import Foundation

/// One 10 ms step of analysis: how strongly each of the 88 keys is sounding,
/// plus the broadband onset measure.
///
/// Arrays are indexed by `Piano.index(midi)` (A0 = 0, C8 = 87). Keys outside
/// the configured range hold `-200` (silence).
public struct AnalysisFrame: Sendable {
    /// Seconds, on the clock the samples were stamped with. This is the time
    /// of the newest sample in the window.
    public var time: TimeInterval

    /// Harmonic-weighted salience of each key, in dB. This is the smooth
    /// measure used for the noise floor, presence and rise tests.
    public var salienceDB: [Float]

    /// True when the key's partial pattern says it is a note of its own (its
    /// fundamental is strong enough, or for bass keys its 2nd and 3rd
    /// partials both are). A key that fails this is only a harmonic or
    /// subharmonic shadow of some other note, and cannot strike.
    public var isOwnNote: [Bool]

    /// Level of the strongest spectral peak at each key's fundamental, in dB.
    public var fundamentalDB: [Float]

    /// Levels of each key's 1st, 2nd and 3rd partials in dB, always measured
    /// on the short window (even for bass keys), for the octave and twelfth
    /// guard. Using the same window as the upper key keeps the comparison
    /// in step: the long window sees a bass note tens of ms later.
    public var guardPartialDB: [[Float]]

    /// True when the key's fundamental is at least `fundamentalMinRatio` of
    /// its strongest partial (strict test, used for wrong-note flags).
    public var strictFundamental: [Bool]
    /// How far each key's strongest low partial sits from where it should
    /// be, in cents (NaN when there is no peak). Steady and near 0 for a
    /// piano; wobbling or off the grid for a voice.
    public var pitchCents: [Float] = []

    /// Spectral flux (mean positive change in log magnitude, dB per bin).
    public var flux: Float

    /// True when `flux` crossed the adaptive onset threshold on this frame.
    public var isOnset: Bool

    /// Signal level of the newest hop, in dBFS, and its sample peak.
    public var rmsDB: Float
    public var peakSample: Float

    /// False until the long analysis window has filled with real audio.
    /// Frames before that are not used for the noise floor or for strikes.
    public var isWarm: Bool

    public static let silenceDB: Float = -200

    public func salience(_ midi: Int) -> Float { salienceDB[Piano.index(midi)] }
}
