import Foundation

/// Every threshold and window length the listening engine uses, in one place.
///
/// Tune these against the scoring harness (`swift run -c release ear-harness`)
/// and record the before/after numbers in the change. Decibel values are
/// relative to a full-scale sine (0 dB = a sine of amplitude 1.0).
public struct EarConfig: Sendable, Codable, Equatable {

    // MARK: Framing

    /// Time between analysis frames. 10 ms gives a verdict quickly.
    public var hopSeconds: Double = 0.010
    /// Analysis window for keys at or above `longWindowBelowMIDI`. Rounded to
    /// the nearest power of two in samples (4096 at 48 kHz, about 85 ms).
    public var shortWindowSeconds: Double = 0.085
    /// Analysis window for bass keys, where adjacent semitones are only a few
    /// hertz apart and a longer window is needed to tell them apart.
    public var longWindowSeconds: Double = 0.170
    /// Keys below this MIDI number are measured on the long window.
    public var longWindowBelowMIDI: Int = 48
    /// FFT length as a multiple of the window length. Zero padding makes the
    /// peak-frequency interpolation more precise.
    public var zeroPadFactor: Int = 2

    // MARK: Supported range

    /// Lowest key the engine will report (C2).
    public var lowestMIDI: Int = 36
    /// Highest key the engine will report (C7).
    public var highestMIDI: Int = 96

    // MARK: Per-key salience

    /// Weight of harmonics 1, 2, 3... when summing a key's salience.
    public var harmonicWeights: [Double] = [1.0, 0.8, 0.6, 0.45, 0.35, 0.25]
    /// How far (in cents) a spectral peak may be from the key's fundamental
    /// and still count as that key.
    public var fundamentalToleranceCents: Double = 40
    /// Tolerance for upper partials. Piano strings are slightly inharmonic,
    /// so partials drift sharp; the expected drift is modelled below and this
    /// is the slack around it.
    public var partialToleranceCents: Double = 35
    /// String inharmonicity coefficient B at middle C. Partial n of a string
    /// sits at n * f0 * sqrt(1 + B n^2).
    public var inharmonicityAtC4: Double = 0.00025
    /// B grows roughly exponentially toward the treble: B(m) = B(C4) * e^(g (m - 60)).
    public var inharmonicityGrowthPerSemitone: Double = 0.06
    /// Partials above this frequency are ignored.
    public var maxPartialHz: Double = 8000
    /// Peaks quieter than this are not considered at all.
    public var minimumPeakDB: Double = -130

    /// A key's fundamental must reach at least this fraction of its strongest
    /// partial (-20 dB) for the key to count as sounding on its own. This
    /// stops a note lighting up the keys an octave or a twelfth below it.
    public var fundamentalMinRatio: Double = 0.1
    /// Bass fundamentals can be very weak on an upright. Below this key, a
    /// key also counts as sounding if its 2nd and 3rd partials are both
    /// present (the octave above has no 3rd partial of this key, the twelfth
    /// above has no 2nd).
    public var weakFundamentalBelowMIDI: Int = 52

    // MARK: Onsets (spectral flux)

    /// Flux is measured on bins between these frequencies.
    public var fluxLowHz: Double = 30
    public var fluxHighHz: Double = 6000
    /// Log-magnitude floor used for flux, so silence does not create flux.
    public var fluxFloorDB: Double = -90
    /// The adaptive threshold is median(recent flux) * scale + offset.
    public var fluxMedianFrames: Int = 40
    public var fluxThresholdScale: Double = 2.0
    public var fluxThresholdOffset: Double = 0.6
    /// Minimum spacing between reported onsets.
    public var onsetMinGapFrames: Int = 5

    // MARK: Strike decisions

    /// A key must be at least this far above its noise floor to count as sounding.
    public var presenceDB: Double = 15
    /// A strike needs the key's salience to have risen by this much compared
    /// with the quietest it has been in the last `riseLookbackFrames`. A note
    /// still ringing from earlier (or held by the pedal) does not rise, so it
    /// is not a new strike.
    public var riseDB: Double = 9
    public var riseLookbackFrames: Int = 12
    /// A smaller rise is enough when a broadband onset (spectral flux) was
    /// seen in the last `onsetAssistFrames` frames. Re-striking a key that is
    /// still ringing only adds a few dB, but it always makes a clear onset.
    public var riseWithOnsetDB: Double = 4
    public var onsetAssistFrames: Int = 4
    /// Ignore keys this far below the loudest sounding key in the frame
    /// (sympathetic resonance, leakage).
    public var relativeToLoudestDB: Double = 18
    /// A rise only becomes a strike if the key keeps sounding (and keeps
    /// passing the own-note and loudness tests) for this many consecutive
    /// frames, counting the first. The attack of any note briefly smears
    /// energy over neighbouring keys for a frame or two; this filters that out.
    public var strikeConfirmFrames: Int = 3
    /// Voice gate: talking and singing near the iPad must not count as
    /// keys. A strike is confirmed over `voiceCheckFrames` frames; from
    /// `voiceSkipFrames` in (once the attack has settled) the key's pitch
    /// must average within `maxPitchOffsetCents` of the tuned key and drift
    /// no more than `maxPitchSlopeCents` per frame. A piano string holds its
    /// pitch on the key; a voice slides (speech, vibrato) or sits between keys.
    public var voiceGate: Bool = true
    public var voiceCheckFrames: Int = 11
    public var voiceSkipFrames: Int = 4
    public var maxPitchOffsetCents: Double = 15
    public var maxPitchSlopeCents: Double = 3
    /// Looser limits for bass keys (below `longWindowBelowMIDI`): their long
    /// analysis window smears the pitch reading of a real note too.
    public var bassMaxPitchOffsetCents: Double = 25
    public var bassMaxPitchSlopeCents: Double = 6
    /// After a sound is rejected as a voice, a broadband onset in the next
    /// this-many seconds is not credited as a re-strike of a ringing key
    /// (it was the voice starting).
    public var voiceHoldSeconds: Double = 0.4
    /// Keys below this are never treated as a voice (voices don't go that low).
    public var voiceLowestMIDI: Int = 40
    /// Expected keys struck within this of each other are a chord, and skip
    /// the voice check: a voice makes one pitch at a time.
    public var chordStartSeconds: Double = 0.3
    /// A key next to (or an octave from) a piano note struck within this
    /// many seconds skips the voice check: the fading neighbour blurs this
    /// key's pitch reading (below middle C especially).
    public var ringingNeighbourSeconds: Double = 1.5
    /// ...unless a voice was heard within this many seconds.
    public var voiceQuietSeconds: Double = 1.5
    /// After a strike, the same key cannot strike again for this many frames.
    public var refractoryFrames: Int = 10
    /// When true, a key strike also needs a broadband spectral-flux onset
    /// within `onsetGateFrames` frames. Guards against slow beating on long
    /// ringing notes being read as new strikes.
    public var requireGlobalOnset: Bool = false
    public var onsetGateFrames: Int = 10

    /// Octave and twelfth guard. If the key an octave (twelfth, two octaves)
    /// below is sounding, this key's own fundamental must be at least this
    /// multiple of that lower key's unshared partials (see
    /// `StrikeDetector.isShadowed`), otherwise it is treated as the lower
    /// note's harmonic.
    public var octaveShadowRatio: Double = 1.1
    public var twelfthShadowRatio: Double = 0.8
    public var doubleOctaveShadowRatio: Double = 0.7
    /// The ratios above are multiplied by this when the lower key is in the
    /// bass (below `weakFundamentalBelowMIDI`), where 2nd partials are strong.
    public var bassShadowRatioScale: Double = 2.0
    /// When a chord expects both a key and its octave, twelfth or double
    /// octave below, the octave guard is eased by this much for the upper
    /// key: the two were asked for together, so the upper key only has to
    /// show some energy of its own, not a lot.
    public var expectedPairShadowRelaxDB: Double = 3
    /// For an expected octave pair, the upper key also counts when the lower
    /// key's 4th partial is at least this much above its 3rd (an upper note
    /// boosts only the lower note's even partials).
    public var octavePairEvenBoostDB: Double = 2.5
    /// The octave guard lets a key through when its own fundamental rose by
    /// at least `shadowEscapeRiseDB` over the last few frames while the lower
    /// key's unshared partials rose at least `shadowEscapeMarginDB` less: a
    /// fresh note over a lower note that is only ringing.
    public var shadowEscapeRiseDB: Double = 9
    public var shadowEscapeMarginDB: Double = 6
    /// ...and only if the lower key was already ringing steadily: its
    /// unshared partials rose by no more than this.
    public var shadowEscapeMaxLowerRiseDB: Double = 4
    /// A lower key can only shadow this one if its own fundamental is within
    /// this many dB of its 2nd/3rd partials and of this key's fundamental.
    public var shadowParentFundamentalDB: Double = 20

    /// Re-strike attribution. Re-striking a key that is still ringing can add
    /// almost nothing to its level (the new vibration can even partly cancel
    /// the old), but it always makes a broadband onset. If an onset is seen,
    /// no other key strikes within `ringingOnsetWindowFrames`, and every
    /// expected key is sounding, the onset is credited to the expected keys.
    public var creditRingingOnOnset: Bool = true
    public var ringingOnsetWindowFrames: Int = 8
    /// In a chord, a key credited as "re-struck while ringing" must gain at
    /// least this much level after the onset.
    public var ringingRestrikeRiseDB: Double = 1.5
    /// The same for a single ringing note, when the voice gate is on.
    public var singleRestrikeRiseDB: Double = 0.5
    /// Carry-over: a note struck at most this long before the next step is
    /// asked for still counts for it, if it came at least
    /// `carryOverGapSeconds` after the strike that finished the last step.
    public var carryOverSeconds: Double = 0.8
    public var carryOverGapSeconds: Double = 0.12

    /// A key still ringing when a new step starts cannot be struck again
    /// by a real hand this soon. A "strike" of it in this window is the
    /// attack of the previous step's note leaking into its neighbour.
    public var ringingRestrikeGuardSeconds: Double = 0.1

    /// All notes of a chord must strike within this window.
    public var gatherWindowSeconds: Double = 0.120
    /// An expected note that is still held keeps counting toward its chord
    /// for this long after it was struck, so a chord whose hands land a few
    /// hundred milliseconds apart is still accepted (kids in wait mode do
    /// this all the time). Set it to `gatherWindowSeconds` for strict timing.
    public var heldNoteGatherSeconds: Double = 1.0

    // MARK: Wrong notes (be forgiving)

    /// A key that was sounding at any point between these two times before
    /// it "struck" is never flagged as wrong: it is a note still ringing
    /// from an earlier step, lifted for a moment by a new note's attack or a
    /// shared overtone, not a fresh mistake. (The minimum age skips the
    /// strike's own attack.)
    public var wrongRingingLookbackSeconds: Double = 0.25
    public var wrongRingingMinAgeSeconds: Double = 0.03
    /// A key struck this recently is never flagged wrong when it seems to
    /// strike again (a held note re-detected under the other hand).
    public var heldNoteMemorySeconds: Double = 4.0
    /// A lower key only excuses a wrong-looking key as its overtone if it
    /// actually struck within this many seconds.
    public var parentStrikeMemorySeconds: Double = 6

    /// A non-expected key is flagged only if it is this far above its floor...
    public var wrongPresenceDB: Double = 24
    /// ...is within this many dB of the loudest key...
    public var wrongRelativeToLoudestDB: Double = 9
    /// ...and stays that way (and unexplained as a harmonic) for this many
    /// frames. Long enough for a bass note on the long window to show up and
    /// claim its harmonics.
    public var wrongPersistFrames: Int = 8
    /// A lower sounding key whose fundamental is weak still excuses a
    /// candidate as its harmonic if it is within this many dB of it.
    public var parentLoudnessMarginDB: Double = 6

    // MARK: Noise floor

    /// With no calibration, the first frames after start are treated as
    /// room silence and averaged into a floor.
    public var autoFloorFrames: Int = 20
    /// The floor is this percentile of each key's salience during silence...
    public var floorPercentile: Double = 0.95
    /// ...plus this margin.
    public var floorMarginDB: Double = 3

    // MARK: Timing

    /// Subtracted from the frame time to estimate when the key was struck.
    /// The window has to fill partly before a note is visible.
    public var onsetLatencyCompensationSeconds: Double = 0.03

    public init() {}

    public static let `default` = EarConfig()

    /// Inharmonicity coefficient for a key.
    public func inharmonicity(_ midi: Int) -> Double {
        let b = inharmonicityAtC4 * exp(inharmonicityGrowthPerSemitone * Double(midi - 60))
        return min(max(b, 0.00005), 0.02)
    }
}
