import Foundation

/// The checker's answer about one attempt at the expected notes.
public struct Verdict: Sendable, Equatable {
    /// What the lesson asked for.
    public var expected: Set<Int>
    /// Expected notes that were heard.
    public var matched: Set<Int>
    /// Expected notes that were not heard.
    public var missing: Set<Int>
    /// Notes that were clearly played but not expected. Deliberately
    /// conservative: a false "wrong" is worse for a kid than a missed one.
    public var wrong: Set<Int>
    /// Best estimate of when the keys were struck (frame clock).
    public var onsetTime: TimeInterval
    /// When the verdict was reached (frame clock).
    public var decidedAt: TimeInterval

    public init(expected: Set<Int>, matched: Set<Int>, missing: Set<Int>, wrong: Set<Int>,
                onsetTime: TimeInterval, decidedAt: TimeInterval) {
        self.expected = expected
        self.matched = matched
        self.missing = missing
        self.wrong = wrong
        self.onsetTime = onsetTime
        self.decidedAt = decidedAt
    }

    /// Every expected note was heard together.
    public var isCorrect: Bool { missing.isEmpty && !expected.isEmpty }
}

/// The heart of the app's listening: "did these specific notes just sound?"
///
/// Set the expected notes with `expect(_:)`, then feed every analysis frame
/// to `process(_:)`. It returns a `Verdict`:
/// - as soon as all expected notes have struck within the gather window
///   (`isCorrect == true`; at most one per `expect` call), or
/// - when a burst of playing ends without the expected notes, so the app can
///   show what it heard (`isCorrect == false`).
///
/// Strikes from before the last `expect` call never count, so repeated
/// notes each need their own fresh strike.
public final class ExpectationChecker {
    public let config: EarConfig
    public let detector: StrikeDetector

    public private(set) var expected: Set<Int> = []
    private var satisfied = false

    private var recent: [Strike] = []           // expected-note strikes this attempt
    private var clusterStart: TimeInterval?
    private var clusterMatched: Set<Int> = []
    private var wrongCandidates: [Int: Int] = [:] // midi -> frames persisted
    private var confirmedWrong: Set<Int> = []
    private var onsetWatch: OnsetWatch?
    /// The previous frame's sounding keys and levels.
    private var previous: StrikeFrame?
    /// When each key last struck (detector clock), whatever was expected.
    /// Every strike of the last second, kept so a note played just before
    /// the next step was asked for still counts (see `expect`).
    private var strikeLog: [Strike] = []
    /// When the strikes behind the last correct verdict started.
    private var lastVerdictStrikeTime: TimeInterval?
    private var lastStrikeTime = [TimeInterval](repeating: -.infinity, count: Piano.keyCount)
    /// The strike before the newest, per key (see `recentlyStruck`).
    private var priorStrikeTime = [TimeInterval](repeating: -.infinity, count: Piano.keyCount)
    /// Recent frames' sounding keys, oldest first (about the last 0.3 s).
    private var soundingHistory: [(time: TimeInterval, sounding: [Bool])] = []
    /// Time of the last frame seen when `expect` was called.
    private var expectedSince: TimeInterval = -.infinity
    /// Expected keys already sounding when `expect` was called.
    private var ringingAtExpect: Set<Int> = []
    /// When a sound was last rejected as a voice.
    private var lastVoiceAt: TimeInterval = -.infinity

    private struct OnsetWatch {
        var start: TimeInterval
        var framesLeft: Int
        var otherKeyStruck = false
        /// Expected keys already sounding just before the onset, with their
        /// level then, and the highest level each reached since.
        var ringingBefore: [Int: Float] = [:]
        var peak: [Int: Float] = [:]
        /// Each ringing key's pitch on every watch frame (for the voice check).
        var pitch: [Int: [Float]] = [:]
    }

    /// Intervals (in semitones) at which the partials of a note fall on
    /// other keys: octave, twelfth, two octaves, major 17th, 19th, minor 21st, three octaves.
    static let harmonicIntervals: Set<Int> = [12, 19, 24, 28, 31, 34, 36]

    public init(config: EarConfig = .default, noiseFloor: NoiseFloor? = nil) {
        self.config = config
        self.detector = StrikeDetector(config: config, noiseFloor: noiseFloor)
    }

    /// Starts a new attempt. Pass an empty set for a rest (nothing is judged).
    public func expect(_ notes: Set<Int>) {
        expected = notes
        // Expecting nothing means the ear is "deaf" (a demo or applause from
        // the iPad's own speaker). Forget earlier strikes so none of them can be
        // carried over and credited to the kid once listening resumes.
        if notes.isEmpty { strikeLog.removeAll() }
        detector.expectedKeys = notes
        detector.shadowRelaxedKeys = notes.filter { m in [12, 19, 24].contains { notes.contains(m - $0) } }
        satisfied = false
        expectedSince = previous?.time ?? -.infinity
        // "Ringing" = sounding in any of the last few frames: a fading
        // note can drop out of `sounding` for a frame or two.
        ringingAtExpect = notes.filter { m in soundingHistory.contains { $0.sounding[Piano.index(m)] } }
        recent.removeAll()
        clusterStart = nil
        clusterMatched.removeAll()
        wrongCandidates.removeAll()
        confirmedWrong.removeAll()
        onsetWatch = nil
        // Carry-over: kids do not wait for the screen. If the last note was
        // confirmed late, the next one may already have been played; it
        // counts if it was struck after the last verdict's own strike.
        if !notes.isEmpty, let last = lastVerdictStrikeTime, let now = previous?.time {
            let carried = strikeLog.filter {
                notes.contains($0.midi) && $0.time > last + config.carryOverGapSeconds
                    && now - $0.time <= config.carryOverSeconds
            }
            if !carried.isEmpty {
                recent = carried
                clusterStart = carried.map(\.time).min()
                clusterMatched = Set(carried.map(\.midi))
            }
        }
    }

    /// Runs the strike detector on a frame and judges it.
    @discardableResult
    public func process(_ frame: AnalysisFrame) -> Verdict? {
        process(detector.process(frame))
    }

    /// Judges an already-detected frame (lets a future MIDI source, or a
    /// view that also wants the strikes, share the detector).
    @discardableResult
    public func process(_ sf: StrikeFrame) -> Verdict? {
        let before = previous
        if sf.isReady {
            for strike in sf.strikes {
                let k = Piano.index(strike.midi)
                priorStrikeTime[k] = lastStrikeTime[k]
                lastStrikeTime[k] = strike.time
            }
            previous = sf
            // While deaf, strikes are the iPad itself: never log them for carry-over.
            if !expected.isEmpty { strikeLog.append(contentsOf: sf.strikes) }
            strikeLog.removeAll { sf.time - $0.time > 1.0 }
            soundingHistory.append((sf.time, sf.sounding))
            while let first = soundingHistory.first, sf.time - first.time > config.wrongRingingLookbackSeconds + 0.05 {
                soundingHistory.removeFirst()
            }
        }
        guard sf.isReady, !expected.isEmpty, !satisfied else { return nil }
        let now = sf.time
        let hop = config.hopSeconds

        // 1. New strikes. An onset opens a "ringing re-strike" watch when
        //    some expected keys were already sounding just before it (see
        //    step 4). Only a fresh onset counts: one that starts after this
        //    attempt began. The tail of the onset that finished the last
        //    step must not credit a note still ringing from before it.
        if !sf.voices.isEmpty { lastVoiceAt = now; onsetWatch?.otherKeyStruck = true }
        if sf.frame.isOnset, onsetWatch == nil, let before, !before.frame.isOnset, before.time >= expectedSince {
            var ringing: [Int: Float] = [:]
            for m in expected where before.isSounding(m) { ringing[m] = before.frame.salienceDB[Piano.index(m)] }
            if !ringing.isEmpty {
                // With the voice gate on, wait long enough for a voice that
                // started with this onset to be recognised.
                let frames = max(config.ringingOnsetWindowFrames, config.voiceGate ? config.voiceCheckFrames + 2 : 0)
                onsetWatch = OnsetWatch(start: now, framesLeft: frames, ringingBefore: ringing, peak: ringing)
            }
        }
        if var watch = onsetWatch {
            for m in watch.ringingBefore.keys {
                let k = Piano.index(m)
                watch.peak[m] = max(watch.peak[m] ?? -200, sf.frame.salienceDB[k])
                if k < sf.frame.pitchCents.count { watch.pitch[m, default: []].append(sf.frame.pitchCents[k]) }
            }
            onsetWatch = watch
        }
        for strike in sf.strikes {
            if onsetWatch != nil, !expected.contains(strike.midi), !isHarmonicOfExpected(strike.midi) {
                onsetWatch?.otherKeyStruck = true
            }
            if clusterStart == nil { clusterStart = now }
            if expected.contains(strike.midi) {
                if ringingAtExpect.contains(strike.midi), strike.time - expectedSince < config.ringingRestrikeGuardSeconds { continue }
                recent.append(strike)
                clusterMatched.insert(strike.midi)
            } else if wrongCandidates[strike.midi] == nil, isWrongCandidate(strike, sf) {
                wrongCandidates[strike.midi] = 0
            }
        }

        // 2. A wrong note must stay loud, and not look like a harmonic of
        //    something else, for several frames in a row before it counts.
        //    A frame where it looks like a harmonic restarts the count but
        //    keeps the candidate: the attack of a real wrong note can briefly
        //    smear into a phantom key below it (e.g. A4 lights D3 for a
        //    frame or two), and that must not hide the wrong note for good.
        for (midi, frames) in wrongCandidates where !confirmedWrong.contains(midi) {
            let k = Piano.index(midi)
            let stillLoud = sf.sounding[k]
                && sf.aboveFloorDB[k] >= Float(config.wrongPresenceDB)
                && sf.frame.salienceDB[k] >= sf.loudestDB - Float(config.wrongRelativeToLoudestDB)
            if !stillLoud {
                wrongCandidates[midi] = nil
            } else if isExcusedAsHarmonic(midi, level: sf.frame.salienceDB[k], sf) {
                wrongCandidates[midi] = 0
            } else {
                wrongCandidates[midi] = frames + 1
                if frames + 1 >= config.wrongPersistFrames { confirmedWrong.insert(midi) }
            }
        }

        // 3. Chord gather: all expected notes within the window.
        recent.removeAll { strike in
            let age = now - strike.time
            if age <= config.gatherWindowSeconds { return false }
            // Older strikes still count while the key is held down.
            return age > config.heldNoteGatherSeconds || !sf.isSounding(strike.midi)
        }
        let struck = Set(recent.map(\.midi))
        if expected.isSubset(of: struck) {
            let onset = (recent.map(\.time).min() ?? now) - config.onsetLatencyCompensationSeconds
            let v = Verdict(expected: expected, matched: expected, missing: [], wrong: confirmedWrong,
                            onsetTime: onset, decidedAt: now)
            satisfied = true
            lastVerdictStrikeTime = recent.map(\.time).max()
            return v
        }

        // 4. Re-strike of a key that is still ringing (see EarConfig.creditRingingOnOnset).
        if var watch = onsetWatch {
            watch.framesLeft -= 1
            onsetWatch = watch
            if watch.framesLeft <= 0 {
                onsetWatch = nil
                // Every expected key must be either freshly struck, or have
                // been ringing before the onset and still be sounding. For
                // chords, a ringing key must also have gained a little level
                // at the onset: a key that only lights up from another
                // note's overtones (C2 lights D5) gains nothing.
                let struck = Set(recent.map(\.midi))
                // Single notes too when guarding against voices: a syllable's
                // onset adds nothing to the ringing key; a real re-strike does.
                let riseNeeded = Float(expected.count > 1 ? config.ringingRestrikeRiseDB
                                       : (config.voiceGate ? config.singleRestrikeRiseDB : -100))
                let ok = expected.allSatisfy { m in
                    if struck.contains(m) { return true }
                    guard let level = watch.ringingBefore[m], sf.isSounding(m) else { return false }
                    // Someone talking or singing on that pitch is not a re-strike.
                    // A re-strike over the old ringing tone wobbles the pitch
                    // for a few frames while the two mix, so judge the
                    // settled part.
                    if config.voiceGate, StrikeDetector.isVoiceLike(Array((watch.pitch[m] ?? []).dropFirst(3)), midi: m, config: config) { return false }
                    return (watch.peak[m] ?? level) - level >= riseNeeded
                }
                // Someone was just talking: the onset was most likely them.
                let voiceNearby = config.voiceGate && now - lastVoiceAt <= config.voiceHoldSeconds
                if config.creditRingingOnOnset, !watch.otherKeyStruck, !voiceNearby, ok {
                    satisfied = true
                    lastVerdictStrikeTime = max(watch.start, recent.map(\.time).max() ?? watch.start)
                    return Verdict(expected: expected, matched: expected, missing: [], wrong: confirmedWrong,
                                   onsetTime: watch.start - config.onsetLatencyCompensationSeconds, decidedAt: now)
                }
            }
        }

        // 5. A burst of playing ended without the expected notes.
        if let start = clusterStart,
           now - start >= config.gatherWindowSeconds + Double(config.wrongPersistFrames) * hop {
            defer {
                clusterStart = nil
                clusterMatched.removeAll()
                wrongCandidates.removeAll()
                confirmedWrong.removeAll()
            }
            if !clusterMatched.isEmpty || !confirmedWrong.isEmpty {
                let matched = clusterMatched.intersection(expected)
                return Verdict(expected: expected, matched: matched, missing: expected.subtracting(matched),
                               wrong: confirmedWrong, onsetTime: start - config.onsetLatencyCompensationSeconds,
                               decidedAt: now)
            }
        }
        return nil
    }

    /// True when `midi` could be a partial of an expected note, or of a lower
    /// key that is really sounding. A lower key counts if its own fundamental
    /// is really there, or if it is about as loud overall (a real parent note
    /// contains this key's energy as a partial, so it is at least nearly as
    /// loud). Bass keys can briefly look "sounding" from the smeared attack of
    /// a higher note; those phantoms are much quieter.
    private func isExcusedAsHarmonic(_ midi: Int, level: Float, _ sf: StrikeFrame) -> Bool {
        for interval in Self.harmonicIntervals {
            let lower = midi - interval
            if expected.contains(lower) { return true }
            guard lower >= config.lowestMIDI, sf.isSounding(lower) else { continue }
            let li = Piano.index(lower)
            // Only a key that was really played can excuse its overtones.
            // Two held notes can add up to a phantom bass key (D4 + A4 are
            // the 2nd and 3rd partials of a D3 nobody played).
            guard sf.time - lastStrikeTime[li] <= config.parentStrikeMemorySeconds else { continue }
            if sf.frame.strictFundamental[li]
                || sf.frame.salienceDB[li] >= level - Float(config.parentLoudnessMarginDB) { return true }
        }
        return false
    }

    /// Was this key sounding at any point shortly before it struck?
    private func wasAlreadyRinging(_ strike: Strike) -> Bool {
        let k = Piano.index(strike.midi)
        return soundingHistory.contains { entry in
            let age = strike.time - entry.time
            return age >= config.wrongRingingMinAgeSeconds && age <= config.wrongRingingLookbackSeconds && entry.sounding[k]
        }
    }

    /// Was this key struck a moment ago? A held note (a left-hand chord
    /// under a moving melody) can fade below "sounding" and then seem to
    /// strike again when the other hand plays. That is the kid holding a
    /// key, not a new wrong note.
    private func recentlyStruck(_ strike: Strike) -> Bool {
        let k = Piano.index(strike.midi)
        return strike.time - priorStrikeTime[k] <= config.heldNoteMemorySeconds
    }

    private func isHarmonicOfExpected(_ midi: Int) -> Bool {
        Self.harmonicIntervals.contains { expected.contains(midi - $0) }
    }

    /// The forgiving wrong-note rule starts here: a strike that is clearly
    /// loud and has its own fundamental becomes a candidate. Whether it is
    /// just a harmonic of something else is judged frame by frame in step 2.
    /// Octaves and twelfths of an expected note are never candidates.
    private func isWrongCandidate(_ strike: Strike, _ sf: StrikeFrame) -> Bool {
        !wasAlreadyRinging(strike)
            && !recentlyStruck(strike)
            && strike.strictFundamental
            && strike.aboveFloorDB >= Float(config.wrongPresenceDB)
            && strike.levelDB >= sf.loudestDB - Float(config.wrongRelativeToLoudestDB)
            && !isHarmonicOfExpected(strike.midi)
    }
}
