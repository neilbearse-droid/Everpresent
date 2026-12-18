# Piano Teacher

A family-only iPad app that teaches piano. The iPad sits on the music stand,
shows a note, listens through its microphone, and says whether the right
key was played. Built to the spec in Neil's build document; this folder is
self-contained and has nothing to do with the Everpresent code around it.

**Status: phases 1 (Ear, single notes) and 2 (Learn mode) are built and
waiting for their first run on the real piano and iPad.** Phase 3 (intervals
and chords) does not start until Neil has reviewed them.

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
    Sources/PianoLessons/        lessons (no UIKit/SwiftUI)
      Lesson.swift               lesson JSON format, validation, LessonLibrary
      WaitMode.swift             Learn-mode flow: steps, verdicts, accuracy, stars
      ScoreLayout.swift          where every note, rest, stem and finger goes
      Lessons/*.json             the bundled lessons
    Sources/PianoSynth/          synthetic piano tones for tests
    Sources/EarScoring/          fixture runner + precision/recall report
    Sources/EarHarness/          `ear-harness` command line
    Tests/PianoEarTests/         unit tests (swift-testing)
    Tests/Fixtures/real/         real recordings from EarLab go here
    tools/make_lessons.py        writes Lessons/*.json (beats always add up)
    tools/render_scores.py       draws lesson layouts to HTML for checking
  PianoTeacherApp/
    PianoTeacher.xcodeproj       iPad app project (links ../PianoEar)
    PianoTeacher/
      App/                       app entry, home screen
      Audio/                     MicrophoneInput (AVAudioEngine tap), EarSession
      Notation/                  Bravura glyphs, ScoreView (scrolling lesson score),
                                 grand staff, on-screen keyboard
      Learn/                     lesson list (stars, unlocking) and LearnView
      Practice/                  Find the Note (phase 1 goal screen)
      Calibration/               set-up wizard: silence, A4, loud/soft
      EarLab/                    debug heat map + fixture recorder
      Storage/                   SwiftData: calibrations, lesson results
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
6. **Piano or voice?** (Dec 2026.) Before a strike counts, the ear watches the
   key's pitch for about 110 ms (11 frames, skipping the first 4 while the
   hammer settles). A piano string holds one steady pitch close to the key's
   tuning. A voice doesn't: speech glides, singing wobbles (vibrato) and is
   rarely spot on the key. If the pitch is more than 15 cents off the key
   (25 in the bass), drifts more than 3 cents a frame (6 in the bass), or
   keeps dropping out, it's a voice and is ignored. Keys below E2 skip the
   check (voices don't go that low). Exceptions so real playing isn't slowed
   down: a note of an expected chord, and a note right beside one just
   played (whose ringing blurs the pitch). While someone is talking, the
   "re-struck ringing note" credit is held off for 0.4 s. Knobs:
   `voiceGate`, `voiceCheckFrames`, `maxPitchOffsetCents`… in `EarConfig`.
   Cost: verdicts now arrive about 120–140 ms after the key instead of
   about 50 ms, which is why Play mode keeps each step open 0.2 s longer
   (`PlayTiming.verdictGrace`). Synthetic voices (men, women, children;
   talking and singing; across the room and close) are in the harness as
   `neg: voice` and `piano + talking`. Every voice from across the room is
   ignored; loud singing right next to the iPad still gets through about one
   time in five.

## Harness results (synthetic fixtures)

`cd PianoEar && swift run -c release ear-harness` (about 22 s, 1219 trials; add `--problems`
to list each failure, `--trace "<trial name>"` for a frame-by-frame dump).

```
category              trials  recall  false-acc  false-wrong  true-wrong  latency ms (mean/p95)
single                   183  100.0%    0.0%       0.0%          0        43 /   70
neg: neighbour           120      -    0.0%       0.0%        105         - /    -
neg: octave/12th         140      -    4.3%       0.0%         75        55 /   70
neg: octave pair, one     91      -    8.8%       0.0%          0        58 /   80
neg: half a dyad          57      -    0.0%       0.0%          0         - /    -
interval                 144   95.1%    0.7%       0.0%          0        53 /   97
triad                     90   98.9%    0.0%       0.0%          0        51 /   74
hands together            60   96.7%    0.0%       0.0%          0        66 /  101
neg: chord + unplayed    120      -    6.7%       0.0%          0         - /    -
hands staggered           60   95.0%    0.0%       0.0%          0        53 /  100
neg: triad missing a      45      -    0.0%       0.0%          0         - /    -
repeated                  40  100.0%    0.0%       0.0%          0        55 /   86
soft                      19  100.0%    0.0%       0.0%          0        52 /   60
pedal                     30  100.0%    1.3%       0.0%          0        45 /   70
neg: silence              20      -    0.0%       0.0%          0         - /    -
```

- *recall*: correct verdicts that should have happened. *false-acc*: correct
  verdicts that should not have (per step). *false-wrong*: "wrong note" flags on
  notes nobody played. *true-wrong*: wrong notes correctly named.
- "neg" rows play one thing and expect another (a neighbouring key, the octave,
  half of a two-note chord, a chord missing a note, nothing at all).
- "hands together" is a left-hand note or fifth (C2–G3) with a right-hand note,
  third, sixth or triad (C4–G5), struck within 30 ms. "hands staggered" is the
  same with one hand 150–600 ms ahead of the other.
- **These are synthetic. The spec's bars are measured on real recordings,** and
  a synthesiser is kinder than a real upright in a real room. Expect the numbers
  to drop on the first real fixtures; that is what they are for.

Known weak spots (as the spec predicted):
- The lowest bass (C2–D2) can still be heard as its octave or twelfth.
- Seconds (semitone or whole tone) below about D4 are hard to separate. Most
  of the remaining interval misses are these.
- **An octave struck by both hands at the same instant** (C3 under C4). The
  upper note looks like the lower note's overtone. Relaxing the guard for an
  expected pair helps on paper, but it costs a lot: "octave pair, one played"
  false accepts go from 9% to 19–24%. So the lessons avoid that voicing
  instead (Ode to Joy bar 7). Real recordings should decide this.

## Learn mode (phase 2)

**Lessons** are JSON files in `PianoEar/Sources/PianoLessons/Lessons/`:

```json
{ "id": "03-five-finger-walk", "order": 3, "title": "Five-Finger Walk",
  "summary": "Climb up to G and back down to C.", "tempo": 80,
  "timeSignature": [4, 4], "keySignature": 0, "hands": "right",
  "events": [ { "beat": 0, "duration": 1, "notes": [60], "hand": "right", "fingers": [1] }, ... ] }
```

`beat` counts quarter notes from the start, `notes` are MIDI numbers (empty =
rest), `keySignature` is sharps (+) or flats (-). Durations the score can draw:
4, 3, 2, 1.5, 1, 0.75 and 0.5 beats. A test checks every bundled lesson: valid,
full bars, no overlaps, every note laid out.

**The starter lessons**, all right hand unless noted. The songs are public
domain tunes in our own simple arrangements.

| # | Lesson | Teaches |
|---|---|---|
| 1 | Hello, Middle C | finding C4; quarter, half and whole notes |
| 2 | C, D, E | fingers 1 to 3 |
| 3 | Five-Finger Walk | C position, up and down |
| 4 | Hot Cross Buns | eighth notes, repeated notes |
| 5 | Left Hand Says Hello | bass clef, left-hand C position, a rest |
| 6 | Ode to Joy | a real tune, dotted quarter + eighth |
| 7 | Waltz in Three | 3/4 time, dotted half notes |

Phase 3 adds intervals, chords and hands together:

| # | Lesson | Teaches |
|---|---|---|
| 8 | Take Turns | hands one after the other |
| 9 | Thirds | two notes at once (right hand) |
| 10 | Your First Chord | C–E–G, broken then together |
| 11 | Left Hand Chords | C, F and G chords in the bass |
| 12 | Ode to Joy, Hands Together | melody over whole-note chords |
| 13 | Twinkle, Twinkle | melody over a walking left hand |

Events in different hands at the same beat form one step: the kid can play
them together or one hand slightly ahead, because a struck note still counts
for up to a second while it rings (`heldNoteGatherSeconds`).

![The lessons as the score renderer lays them out](docs/lesson-scores.png)

**How Learn works:** the score shows the whole lesson and scrolls so the
current note sits a third of the way across. The current note is blue,
played notes turn green, and a wrong note turns the current one orange with
"I heard F. Try E." (or just "Not quite" with helpers off). Notes struck
together count as one step. A partly played chord with nothing wrong is not
held against the kid. Stars: finishing earns 1, 75% of steps right first time
earns 2, 90% earns 3. Each run is saved (stars, accuracy, wrong attempts,
time). The next lesson unlocks when the previous one has any stars. A
parent can unlock everything from the "Parent" menu in the lesson list.

**Tested without a piano:** a synthetic kid plays every bundled lesson on the
synthetic piano through the real analyser and checker, holding each note for
its written length. All 13 finish with 3 stars and no false "wrong" flags.
The hands-together lessons also finish with the left hand up to 0.25 s early. Hitting A4 instead of E4 is flagged once and
the lesson carries on. (That test found a bug: a wrong note's attack could
briefly look like a harmonic of a phantom bass key and never get flagged.
Fixed in `ExpectationChecker`; the harness numbers did not change.)

## Neil: getting it onto the iPad

1. On the Mac: open `PianoTeacherApp/PianoTeacher.xcodeproj` in Xcode 16 or later.
2. Select the PianoTeacher target > Signing & Capabilities > pick your Team.
   Change the bundle id from `family.pianoteacher.app` if Xcode asks.
3. Plug in the iPad, pick it as the run destination, press Run.
   (The app code has not been compiled yet: it was written in a Linux container
   without the iOS SDK. Expect a few small compile fixes on first build; paste
   any errors back to Claude.)
4. In the app: **Set Up the Piano** (30 seconds), then **Find the Note**,
   then **Learn** > lesson 1. Hand the iPad to a kid and watch: can they get
   through a lesson without help? Note anything confusing.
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

## Phase 2 acceptance

- [x] Score renderer: clefs, key and time signatures, whole to eighth notes and
      rests, dots, accidentals, ledger lines, bar lines, finger numbers
- [x] Lesson JSON format, 7 single-hand lessons, wait-mode flow, stars, saved results
- [x] Every lesson completes end to end on the synthetic piano
- [ ] **On the iPad:** a kid completes a lesson start to finish without help

## Phase 3 acceptance

- [x] Checker and fixtures extended: hands together, staggered hands, chords
      missing a note, an octave pair with one note played
- [x] Synthetic interval bar (95.1% vs 95%) and triad bar (98.9% vs 90%) met,
      0% false "wrong" flags
- [x] Chord notation: seconds on both sides of the stem, accidental columns,
      finger stacks in pitch order, score grows to fit
- [x] Hands-together lessons complete in wait mode on the synthetic piano
- [ ] **On the iPad:** the interval and triad bars on real recordings

## Play mode and progress (phase 4)

**Play mode** (Lessons → Play): after one bar of count-in, the music
scrolls past a blue hit line at 50, 75 or 100% of the lesson's tempo. Each
step is judged when it is played: *on time* within 100 ms of its beat (or
15% of a beat at slow speeds). A right note still counts as *early* up to
75% of the gap to the note before, and as *late* up to half the gap to the
note after; past that it is *missed*. A note played even earlier isn't
counted ("Wait for it…"), so the kid can play it again on the beat. These
windows were widened after a real recording showed a beginner playing every
note right but rushing up to half a second ahead, which the old ±150 ms
rule scored as misses. When the last three notes average more than 120 ms
early or late, Pip says "Slow down" or "Catch up", and the finish screen
gives a timing tip.
Wrong notes are flagged on the keyboard but never stop the music. The score
gives 1 point for on time and 0.7 for early or late. Stars: 50% earns one,
75% two, 90% three. The metronome is visual only (beat dots), so the iPad
stays silent.
The timing logic is `PlayModeSession` in `PianoLessons`, pure and tested.

**Timing Check** (home screen): the kid plays middle C on 8 beats. The
median gap between beat and heard onset is saved and taken off every
Play-mode note (`LatencyEstimator`). Default 30 ms.

**Players:** up to six local profiles (name and colour, no passwords),
picked on the home screen. Stars, results and practice time belong to the
current player. Results from before profiles existed count for everyone.

**Practice time and streaks:** every listening screen logs the time it was
open, at most 30 minutes per visit (`PracticeLog`). A day with at least a
minute counts toward the streak. If today has no practice yet, the streak
still counts up to yesterday, so it doesn't look broken first thing in the
morning (`PracticeStats`).

**Grown-ups** (press and hold the grey card): for each kid, the streak,
minutes this week and over 4 weeks, lessons finished, stars, a 28-day
minutes chart, and the last thing played. Settings there: unlock all
lessons, helpers on or off, and the timing offset.

**Free Play:** names each note it hears and lights it on a 5-octave
keyboard.

**The full curriculum, 30 lessons:**

| # | Lesson | # | Lesson |
|---|---|---|---|
| 14 | Find Every C | 23 | Meet B Flat (key of F) |
| 15 | Steps and Skips | 24 | Fourths and Fifths |
| 16 | Left Hand Walk | 25 | Left Hand Fifths |
| 17 | Mary Had a Little Lamb | 26 | Right Hand Chords |
| 18 | Au Clair de la Lune | 27 | Au Clair, Hands Together |
| 19 | Frère Jacques | 28 | Jingle Bells (chorus) |
| 20 | Middle C Position | 29 | Minuet in G |
| 21 | G Position | 30 | Minuet in G, Hands Together |
| 22 | Meet F Sharp (key of G) | | |

All are public-domain tunes in our own simple arrangements.

**Tested on the synthetic piano:**
- All 30 lessons finish in Learn mode with 3 stars, with no false "wrong"
  flags. The both-hands lessons also finish with the left hand 0.25 s early.
- In Play mode, steady playing earns 3 stars on four lessons.
- Dragging 110 ms behind is judged late, not missed.
- Skipped notes are missed, and exactly those.
- Half speed works.
- The tap-along finds the ear's own delay.

**Ear fixes found by the new tests:**
- A key still ringing from the step before can't "strike" in the first
  0.1 s of a new step (`ringingRestrikeGuardSeconds`). Without this, the
  attack of a new E lifted a fading D next to it, and the D counted for the
  next step.
- The ringing re-strike rule needs a fresh onset that starts after the step
  began.

The harness numbers are unchanged.

## Phase 4 acceptance

- [x] Play mode: scrolling, hit line, judging (on time, early, late,
      missed, with kid-friendly windows), 50/75/100% speed, visual metronome only
- [x] Timing check (tap-along latency)
- [x] Profiles, stars per player, unlocking, parent override
- [x] Daily streak and minutes per day; parent screen with 4 weeks
- [x] Full starter curriculum (30 lessons)
- [ ] **On the iPad:** Play mode timing feels fair after the timing check

## Pip, the listening teacher

The main way to learn is now a path of lessons with Pip, an original
songbird drawn in SwiftUI (`Teacher/Pip.swift`). Home opens on a big
"Continue with Pip" card. The old Learn and Play screens are still there
as "Practise slowly" and "Play in time" in each lesson's popover, and in
the Practice Room.

- **Path** (`Teacher/PathView.swift`): six units of five lessons
  (`Course.units`), on a winding trail. Done lessons turn gold (a crown
  for three stars), the next one pulses with Pip beside it, and later ones
  are locked until the one before has stars. The sidebar shows today's XP
  against a daily goal of 50, and the streak.
- **A lesson** (`Teacher/TeacherView.swift`) is 5 to 9 challenges from
  `Teacher.challenges(for:previous:)`, ordered the way good teachers teach
  (sound before symbol). Why each step is there: `docs/PEDAGOGY.md`.
  1. Warm-up: find a note from *last* lesson (spaced review).
  2. Rhythm echo: Pip taps the opening rhythm on one key; the kid taps it
     back. Judged by `RhythmJudge` (tempo-forgiving, names rushing/dragging).
  3. Copy by ear: Pip plays the first phrase, no music shown.
  4. Name the note: a note from the piece on the staff; tap its letter.
  5. Listen and copy the next phrase, now with the music.
  6. Ear training: which glowing key did Pip play?
  7. Put it together: the first two phrases joined (chunk, then chain).
  8. Duet (even-numbered lessons): Pip asks a musical question, the kid
     improvises an answer and ends on the home note. No wrong answers.
  9. Read and play: the whole piece from the music.
  - **Tricky bit**: if any step is missed twice in a challenge, Pip inserts
    a spot-practice drill on that bar, played three times, before moving on.
- **Gentle retries.** No hearts. A wrong note means "try again" (with what
  Pip heard if note names are on); after two misses Pip lights the key.
  "Hear it again" replays the demo; "Show me" plays and lights the next
  note. XP per challenge: 10 first try, 2 less per miss (never below 4), 3
  after "Show me". Plus 10 for finishing and 5 for a perfect lesson.
- **Demos and the microphone.** The audio session is now `.playAndRecord`
  (speaker output). While Pip plays, `EarSession.demo` tells the checker
  to expect nothing and drops every verdict, then waits a quarter of a
  second for the room to quieten before listening. The voice
  (`DemoVoice`) is tuned to the piano's measured A4, so the demo matches
  the real piano.
- **Tests** (`TeacherTests`): every lesson gives a varied run; phrases
  cover the whole piece; the ear hears Pip's voice as exactly the notes
  meant (so the demo is in tune); a synthetic kid copies every phrase of
  every lesson; and in ear training the wrong glowing key is flagged while
  the right one is accepted.

### Pip acceptance (Neil)

- [ ] Pip's demo is clear from the music stand and not too loud.
- [ ] The ear never marks Pip's own playing (watch for a "Nice!" before the kid plays).
- [ ] A kid can finish lesson 1 with Pip without help.
- [ ] Ear training feels fair (the glowing keys are easy to tell apart).

## Notes for whoever works on this next

- After changing a public struct in PianoEar (for example adding a field to
  `EarConfig`), do a clean build (`rm -rf .build`). SwiftPM's incremental
  release build once kept a stale copy of a struct layout, which showed up as a
  nonsense noise floor and a crash.
- Tune only through `EarConfig`, and paste the harness table into the commit.


## Voice buttons

With both hands on the keys, reaching for the screen is a pain. So the main
buttons in lessons, Play mode and the Arcade ("Let's go!", "Got it", "Next
lesson", "Show me", "Hear it again", "Play again", "Done", "Start") can be
pressed by saying their words. A small green microphone on a button means it
is listening. Speech recognition runs on the iPad only
(`requiresOnDeviceRecognition`), reads the same microphone tap as the ear,
and only runs while such a button is on screen. Matching (`VoiceMatch` in
`PianoLessons`) looks for a button's words among the last few words heard,
longest button first, so chatter does not press anything. A grown-up can
turn it off in Grown-ups → Settings.
