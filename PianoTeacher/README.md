# Piano Teacher

A family-only iPad app that teaches piano. The iPad sits on the music stand,
shows a note, listens through its microphone, and says whether the right
key was played. Built to the spec in Neil's build document; this folder is
self-contained and has nothing to do with the Everpresent code around it.

**Status: phase 1 (Ear, single notes) is built and ready for the first run on
the real piano.** Phase 2 does not start until Neil has reviewed it.

## Layout

```
PianoTeacher/
  PianoEar/                      Swift package: the listening engine (no UIKit/SwiftUI)
    Sources/PianoEar/            the engine the app links
      EarConfig.swift            every threshold and window length, in one struct
      Pitch.swift                MIDI <-> names, Tuning (A4 reference)
      RealFFT.swift              vDSP on Apple, plain-Swift fallback elsewhere
      SpectralAnalyzer.swift     samples -> AnalysisFrame (88-key salience, flux, onsets)
      StrikeDetector.swift       frames -> key strikes (rise, confirm, octave guard)
      ExpectationChecker.swift   "did these notes just sound?" -> Verdict
      NoteInput.swift            NoteEvent, NoteInputSource protocol (MIDI later)
      Calibration.swift          noise floor, tuning estimate, level check
      NoiseFloor.swift, SampleRingBuffer.swift (lock-free), WAVFile.swift
    Sources/PianoSynth/          synthetic piano tones for tests
    Sources/EarScoring/          fixture runner + precision/recall report
    Sources/EarHarness/          `ear-harness` command line
    Tests/PianoEarTests/         unit tests (swift-testing)
    Tests/Fixtures/real/         real recordings from EarLab go here
  PianoTeacherApp/
    PianoTeacher.xcodeproj       iPad app project (links ../PianoEar)
    PianoTeacher/
      App/                       app entry, home screen
      Audio/                     MicrophoneInput (AVAudioEngine tap), EarSession
      Notation/                  Bravura glyphs, grand staff, on-screen keyboard
      Practice/                  Find the Note (phase 1 goal screen)
      Calibration/               set-up wizard: silence, A4, loud/soft
      EarLab/                    debug heat map + fixture recorder
      Storage/                   SwiftData model for calibrations
      Resources/                 Bravura.otf + its SIL OFL licence
```

## PianoEar public API

```swift
// 1. Turn samples into frames (one per 10 ms hop).
let analyzer = SpectralAnalyzer(sampleRate: 48_000, config: .default, tuning: calibration.tuning)
let frames: [AnalysisFrame] = analyzer.process(samples)

// 2. Judge frames against what the lesson expects.
let checker = ExpectationChecker(config: .default, noiseFloor: calibration.noiseFloor)
checker.expect([60])                       // middle C; [60, 64, 67] for a chord; [] for a rest
for frame in frames {
    if let verdict = checker.process(frame) {
        verdict.isCorrect                  // all expected notes struck together
        verdict.matched, verdict.missing   // Set<Int> of MIDI notes
        verdict.wrong                      // clearly wrong notes (deliberately conservative)
        verdict.onsetTime, verdict.decidedAt
    }
}

// 3. Free play: what was struck, as NoteEvents.
let sf = checker.detector.process(frame)   // StrikeFrame: strikes, sounding keys, levels
NoteEventMapper.events(from: sf)

// Calibration helpers
NoiseFloor.measure(from: silentFrames)
CalibrationAnalysis.estimateTuning(samples:sampleRate:)   // .ok(Tuning) / .noNote / .outOfRange
CalibrationAnalysis.levelCheck(frames:midi:floor:)

// Sources
protocol NoteInputSource { var noteEvents: AsyncStream<NoteEvent>; func start() throws; func stop() }
// MicrophoneInput (in the app) conforms; a MIDIInput can later.
```

## How the ear works (short version)

1. **Salience per key.** Two Hann windows (85 ms for C3 and up, 170 ms for the
   bass). The spectrum is reduced to peaks with interpolated frequencies. Each
   key sums the strongest peak near each of its first six partials, allowing
   for string inharmonicity and ±35 cents. Peaks, not raw bins, are what keep a
   loud C#4 from lighting up C4.
2. **Own note test.** A key only counts if its fundamental is at least -20 dB of
   its strongest partial (or, in the bass, if its 2nd and 3rd partials are both
   there). This stops a note lighting up the keys an octave or twelfth below it.
3. **Strike = rise, confirmed.** A key strikes when it is 15 dB over the
   calibrated noise floor, has risen 9 dB over its quietest level in the last
   120 ms (4 dB right after a broadband onset), and keeps that up for 3 frames.
   A note still ringing (or pedalled) does not rise, so it does not count again.
4. **Octave / twelfth guard.** If the key an octave below has a real fundamental,
   this key's fundamental must clearly beat that key's unshared partials.
5. **Checker.** All expected notes must strike within 120 ms. A re-struck note
   that is still ringing is credited from the onset if nothing else was struck.
   Wrong notes are flagged only if loud, not a harmonic of anything sounding,
   and persistent for 80 ms.

## Harness results (synthetic fixtures)

`cd PianoEar && swift run -c release ear-harness` (about 13 s; add `--problems`
to list each failure, `--trace "<trial name>"` for a frame-by-frame dump).

```
category              trials  recall  false-acc  false-wrong  true-wrong  latency ms (mean/p95)
single                   183  100.0%    0.0%       0.0%          0        43 /   70
neg: neighbour           120      -    0.0%       0.0%        105         - /    -
neg: octave/12th         140      -    4.3%       0.0%         75        55 /   70
neg: half a dyad          57      -    1.8%       0.0%          0        80 /   80
interval                 144   96.5%    2.1%       0.0%          0        51 /   77
triad                     90   98.9%    0.0%       0.0%          0        51 /   73
repeated                  40  100.0%    0.0%       0.0%          0        55 /   86
soft                      19  100.0%    0.0%       0.0%          0        52 /   60
pedal                     30  100.0%    2.0%       2.0%          0        46 /   80
neg: silence              20      -    0.0%       0.0%          0         - /    -
```

- *recall*: correct verdicts that should have happened. *false-acc*: correct
  verdicts that should not have (per step). *false-wrong*: "wrong note" flags on
  notes nobody played. *true-wrong*: wrong notes correctly named.
- "neg" rows play one thing and expect another (a neighbouring key, the octave,
  half of a two-note chord, nothing at all).
- **These are synthetic. The spec's bars are measured on real recordings,** and
  a synthesiser is kinder than a real upright in a real room. Expect the numbers
  to drop on the first real fixtures; that is what they are for.

Known weak spots (as the spec predicted): the lowest bass (C2–D2) can still be
heard as its octave or twelfth; semitone pairs below about C4 are hard to
separate (phase 3 material).

## Neil: getting it onto the iPad

1. On the Mac: open `PianoTeacherApp/PianoTeacher.xcodeproj` in Xcode 16 or later.
2. Select the PianoTeacher target > Signing & Capabilities > pick your Team.
   Change the bundle id from `family.pianoteacher.app` if Xcode asks.
3. Plug in the iPad, pick it as the run destination, press Run.
   (The app code has not been compiled yet: it was written in a Linux container
   without the iOS SDK. Expect a few small compile fixes on first build; paste
   any errors back to Claude.)
4. In the app: **Set Up the Piano** (30 seconds), then **Find the Note**.
5. Record fixtures: long-press the "Piano Teacher" title (or use the EarLab
   card in debug builds) > **Record fixtures**. Go through the prompts (about
   60, a few seconds each), press **Make zip to share**, AirDrop the zip to the
   Mac, unzip it into `PianoEar/Tests/Fixtures/real/`, and commit.
6. Try both microphone modes: EarLab has a "Measurement mode" switch. Record a
   few single notes in each and run the harness on both sets.

On the Mac you can also run the engine tests directly:
`cd PianoEar && swift test` and `swift run -c release ear-harness`.

## Phase 1 acceptance

- [x] PianoEar package, synthetic fixtures, scoring harness
- [x] Audio capture, EarLab, calibration, Find the Note screen
- [ ] **On the real piano:** a note on the staff turns green when the right key is played
- [ ] **Single-note bar on real fixtures:** 98% recall, under 1% false "wrong" flags

## Notes for whoever works on this next

- After changing a public struct in PianoEar (for example adding a field to
  `EarConfig`), do a clean build (`rm -rf .build`). SwiftPM's incremental
  release build once kept a stale copy of a struct layout, which showed up as a
  nonsense noise floor and a crash.
- Tune only through `EarConfig`, and paste the harness table into the commit.
