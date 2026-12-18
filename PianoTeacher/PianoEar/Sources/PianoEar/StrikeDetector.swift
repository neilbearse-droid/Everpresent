import Foundation

/// A key that was just struck (a fresh rise in its salience, not a note
/// still ringing from before).
public struct Strike: Sendable, Equatable {
    public var midi: Int
    /// Frame time at which the strike was recognised.
    public var time: TimeInterval
    /// Salience of the key, in dB.
    public var levelDB: Float
    /// How far above the key's noise floor it is, in dB.
    public var aboveFloorDB: Float
    /// Whether the key's own fundamental stands on its own (strict rule).
    public var strictFundamental: Bool
    /// Over the confirmation frames: how much the pitch moved (max − min)
    /// and where it sat on average, in cents from the key. NaN if unknown.
    public var pitchDriftCents: Float = .nan
    public var pitchOffsetCents: Float = .nan
    /// The pitch (cents from the key) on each confirmation frame.
    public var pitchTrack: [Float] = []
}

/// The detector's view of one frame.
public struct StrikeFrame: Sendable {
    public var frame: AnalysisFrame
    public var strikes: [Strike]
    /// Keys at least `presenceDB` above their floor (index = Piano.index).
    public var sounding: [Bool]
    /// Salience minus noise floor for every key.
    public var aboveFloorDB: [Float]
    /// Salience of the loudest sounding key, or silence.
    public var loudestDB: Float
    /// False while the automatic noise floor is still being measured.
    public var isReady: Bool
    /// Keys that rose like a strike but were rejected as a voice
    /// (talking, singing) on this frame.
    public var voices: [Int] = []

    public var time: TimeInterval { frame.time }
    public func isSounding(_ midi: Int) -> Bool { sounding[Piano.index(midi)] }
}

/// Finds key strikes in a stream of analysis frames.
///
/// A key strikes when, on the same frame:
/// 1. it is at least `presenceDB` above its calibrated noise floor, and its
///    partials say it is a note of its own (`AnalysisFrame.isOwnNote`);
/// 2. its salience rose by `riseDB` compared with the quietest it was over
///    the last `riseLookbackFrames` (so a ringing or pedalled note does not
///    count again), or by `riseWithOnsetDB` right after a spectral-flux onset;
/// 3. it is within `relativeToLoudestDB` of the loudest key;
/// 4. it is not explained as the octave, twelfth or double octave of a lower
///    sounding key (its own fundamental must be strong enough);
/// 5. it has settled since its last strike (re-armed), and is past the
///    refractory period;
/// 6. it keeps passing 1, 3 and 4 for `strikeConfirmFrames` frames.
public final class StrikeDetector {
    public let config: EarConfig

    /// The room's noise floor. When nil the first `autoFloorFrames` frames
    /// are used to measure one.
    public var noiseFloor: NoiseFloor?
    /// Keys whose octave guard is eased because the lesson expects them
    /// together with the key an octave, twelfth or double octave below
    /// (set by `ExpectationChecker.expect`).
    public var shadowRelaxedKeys: Set<Int> = []
    /// The notes the lesson currently expects (set by `ExpectationChecker`).
    public var expectedKeys: Set<Int> = []

    private var autoFrames: [AnalysisFrame] = []
    private var history: [[Float]]          // ring of recent salience rows
    private var partialHistory: [[[Float]]]   // ring of guard-partial levels [frame][h][key]
    private var historyIndex = 0
    private var historyCount = 0
    private var refractory: [Int]
    private var armed: [Bool]
    private var pending: [Int]                   // consecutive qualifying frames, 0 = none
    private var pendingSince: [TimeInterval]
    private var pitchLo: [Float], pitchHi: [Float], pitchSum: [Float], pitchN: [Int]
    /// When a sound was last rejected as a voice.
    private var lastVoiceAt: TimeInterval = -.infinity
    /// When each key last struck for real (passed the voice gate).
    private var struckAt: [TimeInterval] = Array(repeating: -.infinity, count: Piano.keyCount)
    /// When each key last started rising (for spotting chords).
    private var risingSince: [TimeInterval] = Array(repeating: -.infinity, count: Piano.keyCount)
    /// Debug: the pitch on each pending frame.
    private var pitchTrack: [[Float]] = Array(repeating: [], count: Piano.keyCount)
    private var framesSinceOnset = Int.max / 2

    public init(config: EarConfig = .default, noiseFloor: NoiseFloor? = nil) {
        self.config = config
        self.noiseFloor = noiseFloor
        history = Array(repeating: [Float](repeating: AnalysisFrame.silenceDB, count: Piano.keyCount),
                        count: max(1, config.riseLookbackFrames))
        partialHistory = Array(repeating: Array(repeating: [Float](repeating: AnalysisFrame.silenceDB, count: Piano.keyCount), count: 3),
                               count: max(1, config.riseLookbackFrames))
        refractory = [Int](repeating: 0, count: Piano.keyCount)
        armed = [Bool](repeating: true, count: Piano.keyCount)
        pending = [Int](repeating: 0, count: Piano.keyCount)
        pendingSince = [TimeInterval](repeating: 0, count: Piano.keyCount)
        pitchLo = [Float](repeating: 0, count: Piano.keyCount)
        pitchHi = pitchLo; pitchSum = pitchLo
        pitchN = [Int](repeating: 0, count: Piano.keyCount)
    }

    private func notePitch(_ k: Int, _ frame: AnalysisFrame, start: Bool) {
        if start { pitchN[k] = 0; pitchSum[k] = 0 }
        guard k < frame.pitchCents.count else { return }
        let c = frame.pitchCents[k]
        pitchTrack[k].append(c)
        guard c.isFinite else { return }
        if pitchN[k] == 0 { pitchLo[k] = c; pitchHi[k] = c } else { pitchLo[k] = min(pitchLo[k], c); pitchHi[k] = max(pitchHi[k], c) }
        pitchSum[k] += c
        pitchN[k] += 1
    }

    /// Forget the recent past (keeps the noise floor).
    public func reset() {
        for i in history.indices { for k in 0..<Piano.keyCount { history[i][k] = AnalysisFrame.silenceDB } }
        historyCount = 0
        for k in 0..<Piano.keyCount { refractory[k] = 0; armed[k] = true; pending[k] = 0 }
        framesSinceOnset = Int.max / 2
    }

    public func process(_ frame: AnalysisFrame) -> StrikeFrame {
        let n = Piano.keyCount
        guard frame.isWarm, let floor = noiseFloor else {
            if frame.isWarm { autoFrames.append(frame) }
            if autoFrames.count >= config.autoFloorFrames {
                noiseFloor = NoiseFloor.measure(from: autoFrames, percentile: config.floorPercentile, marginDB: config.floorMarginDB)
                autoFrames.removeAll()
            }
            pushHistory(frame)
            return StrikeFrame(frame: frame, strikes: [], sounding: [Bool](repeating: false, count: n),
                               aboveFloorDB: [Float](repeating: -200, count: n), loudestDB: AnalysisFrame.silenceDB, isReady: false)
        }

        framesSinceOnset = frame.isOnset ? 0 : framesSinceOnset + 1

        let lowIdx = Piano.index(config.lowestMIDI), highIdx = Piano.index(config.highestMIDI)
        var above = [Float](repeating: -200, count: n)
        var sounding = [Bool](repeating: false, count: n)
        var loudest = AnalysisFrame.silenceDB
        let presence = Float(config.presenceDB)
        for k in lowIdx...highIdx {
            above[k] = frame.salienceDB[k] - floor.keyDB[k]
            if above[k] >= presence && frame.isOwnNote[k] {
                sounding[k] = true
                loudest = max(loudest, frame.salienceDB[k])
            }
        }

        var strikes: [Strike] = []
        var voices: [Int] = []
        let rise = Float(config.riseDB)
        let gateOK = !config.requireGlobalOnset || framesSinceOnset <= config.onsetGateFrames
        let onsetAssist = framesSinceOnset <= config.onsetAssistFrames
        for k in lowIdx...highIdx {
            if refractory[k] > 0 { refractory[k] -= 1 }
            let s = frame.salienceDB[k]
            // Rise against the quietest recent level, but never against
            // anything below the noise floor (silence is not a reference).
            let r = s - max(minimumInHistory(k), floor.keyDB[k])
            if above[k] < presence || r < Float(config.riseWithOnsetDB) * 0.5 { armed[k] = true }

            let qualifies = sounding[k]
                && s >= loudest - Float(config.relativeToLoudestDB)
                && !isShadowed(Piano.midi(index: k), frame: frame, sounding: sounding)

            var decideNow = false
            if pending[k] > 0 && pending[k] < max(1, config.strikeConfirmFrames) {
                // Waiting for confirmation: the key must keep qualifying.
                if qualifies {
                    pending[k] += 1; notePitch(k, frame, start: false)
                    if pending[k] >= config.strikeConfirmFrames { risingSince[k] = pendingSince[k] }
                } else { pending[k] = 0; armed[k] = true }
            } else if pending[k] > 0 {
                // Confirmed; with the voice gate, keep watching its pitch
                // (it need not pass every test now, only keep sounding).
                pending[k] += 1
                notePitch(k, frame, start: false)
                if above[k] < presence { decideNow = true }
            } else if qualifies, armed[k], refractory[k] == 0, gateOK,
                      r >= rise || (onsetAssist && r >= Float(config.riseWithOnsetDB)) {
                pending[k] = 1
                pendingSince[k] = frame.time
                armed[k] = false
                // The first frame of an attack smears pitch; measure from the next.
                pitchN[k] = 0; pitchSum[k] = 0
                pitchTrack[k] = [k < frame.pitchCents.count ? frame.pitchCents[k] : .nan]
            }

            let confirmFrames = max(1, config.strikeConfirmFrames, config.voiceGate ? config.voiceCheckFrames : 0)
            if pending[k] >= confirmFrames || (decideNow && pending[k] >= config.strikeConfirmFrames) {
                pending[k] = 0
                let drift: Float = pitchN[k] >= 2 ? pitchHi[k] - pitchLo[k] : .nan
                let offset: Float = pitchN[k] >= 1 ? pitchSum[k] / Float(pitchN[k]) : .nan
                // An expected chord: another expected key was struck with this
                // one. Close notes blur each other's pitch reading, and a
                // voice cannot sing two of the expected notes at once.
                let started = pendingSince[k]
                let midiK = Piano.midi(index: k)
                let inChord = expectedKeys.count > 1 && expectedKeys.contains(midiK) && expectedKeys.contains { m in
                    m != midiK && (config.lowestMIDI...config.highestMIDI).contains(m)
                        && abs(risingSince[Piano.index(m)] - started) <= config.chordStartSeconds
                }
                // A piano note still ringing a step or two away (or an octave
                // away) blurs this key's pitch reading too.
                // Not while someone is talking: their voice slides from key to key.
                let voiceRecently = frame.time - lastVoiceAt <= config.voiceQuietSeconds
                let besideRinging = !voiceRecently && [-12, -2, -1, 1, 2, 12].contains { d in
                    let j = k + d
                    return j >= 0 && j < n && frame.time - struckAt[j] <= config.ringingNeighbourSeconds
                }
                if config.voiceGate, !inChord, !besideRinging, isVoiceLike(pitchTrack[k], midi: midiK) {
                    // An overtone of a piano note just played is not a voice.
                    let overtone = [12, 19, 24, 28, 31, 34, 36].contains { d in
                        k - d >= 0 && frame.time - struckAt[k - d] <= config.ringingNeighbourSeconds
                    }
                    if !overtone {
                        voices.append(Piano.midi(index: k))
                        lastVoiceAt = frame.time
                    }
                    // Sounds like singing or talking: not a key. Wait for it
                    // to stop before this key can strike again.
                    continue
                }
                refractory[k] = config.refractoryFrames
                struckAt[k] = frame.time
                var strike = Strike(midi: Piano.midi(index: k), time: pendingSince[k], levelDB: s,
                                    aboveFloorDB: above[k], strictFundamental: frame.strictFundamental[k])
                strike.pitchDriftCents = drift
                strike.pitchOffsetCents = offset
                strike.pitchTrack = pitchTrack[k]
                strikes.append(strike)
            }
        }

        pushHistory(frame)
        var out = StrikeFrame(frame: frame, strikes: strikes, sounding: sounding, aboveFloorDB: above,
                              loudestDB: loudest, isReady: true)
        out.voices = voices
        return out
    }

    /// A piano string holds its pitch and sits where the tuning says; a
    /// voice wobbles (vibrato, speech intonation) and lands between keys.
    ///
    /// Judged on the confirmation frames after the attack has settled
    /// (`voiceSkipFrames` in): the average pitch must sit near the key, and
    /// its trend (cents per frame, by least squares) must be flat. Two close
    /// notes in a chord make the reading wobble back and forth around the
    /// key, which averages out; a voice slides one way or sits off the key.
    func isVoiceLike(_ track: [Float], midi: Int) -> Bool { Self.isVoiceLike(track, midi: midi, config: config) }

    public static func isVoiceLike(_ track: [Float], midi: Int, config: EarConfig, offsetMatters: Bool = true) -> Bool {
        // Speaking and singing voices almost never go below E2 (82 Hz), and
        // the long bass window smears pitch there, so the deepest keys skip
        // the check.
        if midi < config.voiceLowestMIDI { return false }
        let start = min(config.voiceSkipFrames, track.count)
        let points = track[start...].enumerated().filter { $0.element.isFinite }
        // A struck string keeps a clear pitch for the whole check; a voice
        // that slid away or stopped leaves gaps.
        let wanted = max(0, config.voiceCheckFrames - config.voiceSkipFrames)
        if offsetMatters, points.count < max(3, wanted - 2) { return true }
        guard points.count >= 3 else { return false }
        let n = Float(points.count)
        let mx = points.reduce(Float(0)) { $0 + Float($1.offset) } / n
        let my = points.reduce(Float(0)) { $0 + $1.element } / n
        var sxx: Float = 0, sxy: Float = 0
        for p in points {
            let dx = Float(p.offset) - mx
            sxx += dx * dx
            sxy += dx * (p.element - my)
        }
        let slope = sxx > 0 ? sxy / sxx : 0
        let bass = midi < config.longWindowBelowMIDI
        let maxOffset = Float(bass ? config.bassMaxPitchOffsetCents : config.maxPitchOffsetCents)
        let maxSlope = Float(bass ? config.bassMaxPitchSlopeCents : config.maxPitchSlopeCents)
        return (offsetMatters && abs(my) > maxOffset) || abs(slope) > maxSlope
    }

    /// True when `midi` looks like a harmonic of a lower sounding key rather
    /// than a note of its own.
    ///
    /// If key L an octave below is sounding, this key's fundamental sits on
    /// L's 2nd partial. It only counts as its own note if it is clearly
    /// stronger than L's partials that this key cannot contribute to (L's 1st
    /// and 3rd). Same idea for the twelfth (L's 3rd partial vs its 1st and
    /// 2nd) and the double octave (L's 4th vs its 1st and 3rd). Comparing with
    /// more than just L's fundamental matters in the bass, where the
    /// fundamental is often far weaker than the 2nd and 3rd partials.
    func isShadowed(_ midi: Int, frame: AnalysisFrame, sounding: [Bool]) -> Bool {
        let own = frame.guardPartialDB[0][Piano.index(midi)]
        for interval in [12, 19, 24] {
            let lower = midi - interval
            guard lower >= config.lowestMIDI else { continue }
            // With the octave in between expected too, the octave check on
            // that key already covers this evidence; a chord like C3 E3 G3 C4
            // spells out C2's partials and invents a phantom C2.
            if interval == 24, expectedKeys.contains(midi), expectedKeys.contains(midi - 12) { continue }
            let li = Piano.index(lower)
            let f1 = frame.guardPartialDB[0][li], f2 = frame.guardPartialDB[1][li], f3 = frame.guardPartialDB[2][li]
            // The lower key must have a fundamental of its own. Without this a
            // fifth (D4 + A4) invents a phantom D3 whose 2nd and 3rd partials
            // they are, and that phantom would then shadow A4.
            let strongestUpper = max(f2, f3)
            guard f1 >= strongestUpper - Float(config.shadowParentFundamentalDB),
                  f1 >= own - Float(config.shadowParentFundamentalDB) else { continue }
            let reference: Float
            let ratio: Double
            switch interval {
            case 12: reference = max(f1, f3); ratio = config.octaveShadowRatio
            case 19: reference = max(f1, f2); ratio = config.twelfthShadowRatio
            default: reference = max(f1, f3); ratio = config.doubleOctaveShadowRatio
            }
            let bass = lower < config.weakFundamentalBelowMIDI
            var threshold = Float(20 * log10(ratio * (bass ? config.bassShadowRatioScale : 1)))
            if shadowRelaxedKeys.contains(midi) { threshold -= Float(config.expectedPairShadowRelaxDB) }
            if own - reference < threshold {
                // An expected octave pair: an upper note adds energy at the
                // lower note's even partials only, so the lower note's 4th
                // partial (the upper note's 2nd) stands out against its 3rd.
                if interval == 12, shadowRelaxedKeys.contains(midi),
                   frame.guardPartialDB[1][Piano.index(midi)] - f3 >= Float(config.octavePairEvenBoostDB) { continue }
                // Escape: the upper key jumped while the lower key's own
                // partials stayed level. That is a fresh strike of the upper
                // key over a lower note that is only ringing (the left hand
                // holds D3, the right hand plays D4), not an overtone.
                let refHarmonics = interval == 19 ? [0, 1] : [0, 2]
                let upRise = own - max(minPartial([0], Piano.index(midi)), -120)
                let refRise = reference - max(minPartial(refHarmonics, li), -120)
                if historyCount >= 3, upRise >= Float(config.shadowEscapeRiseDB),
                   refRise <= upRise - Float(config.shadowEscapeMarginDB),
                   refRise <= Float(config.shadowEscapeMaxLowerRiseDB) { continue }
                return true
            }
        }
        return false
    }

    private func pushHistory(_ frame: AnalysisFrame) {
        history[historyIndex] = frame.salienceDB
        partialHistory[historyIndex] = frame.guardPartialDB
        historyIndex = (historyIndex + 1) % history.count
        historyCount = min(historyCount + 1, history.count)
    }

    /// Lowest level over the recent frames of the loudest of the given
    /// guard partials of key index `k`.
    private func minPartial(_ harmonics: [Int], _ k: Int) -> Float {
        guard historyCount > 0 else { return AnalysisFrame.silenceDB }
        var m = Float.greatestFiniteMagnitude
        for i in 0..<historyCount {
            var level = AnalysisFrame.silenceDB
            for h in harmonics { level = max(level, partialHistory[i][h][k]) }
            m = min(m, level)
        }
        return m
    }

    private func minimumInHistory(_ k: Int) -> Float {
        guard historyCount > 0 else { return AnalysisFrame.silenceDB }
        var m = Float.greatestFiniteMagnitude
        for i in 0..<historyCount { m = min(m, history[i][k]) }
        return m
    }
}
