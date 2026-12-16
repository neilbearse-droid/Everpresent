# Piano Teacher: product direction

**The promise:** ten minutes a day at a real piano, and you can feel yourself
getting better. Pip teaches, the piano is the controller, and the game makes
coming back every day the easy choice.

## The loop

1. **Today** (path sidebar): daily goal, three quests, Family Cup standings.
2. **Play** a 2-minute lesson with Pip: hear it, copy it, read it, own it.
3. **Reward**, layered so there is always something just about to happen:
   - every challenge: sparks, chime, XP, combo flame
   - every lesson: stars, level bar, quest ticks, badges, new clothes for Pip
   - every unit: a boss song and a treasure chest
   - every week: the Family Cup
4. **Come back tomorrow:** new quests, the streak, and the next node pulsing.

## Game systems (rules in `PianoLessons/Gamification.swift`)

| System | Why it works | Details |
|---|---|---|
| **Levels and titles** | A visible long arc. Early levels come fast so the first lesson ends in a level-up. | 60 XP for level 2, +30 per level. Titles: Key Finder → Maestro. |
| **Daily quests** | Three small, specific goals turn "practise" into "do this". | Easy, skill and stretch quest each day, same for both kids. Claim for XP; all three gives a +30 bonus. |
| **Achievements** | Reward habits and skills, not only volume. | 18 bronze, silver and gold badges: Golden Ears, Human Metronome, Comeback Kid, Week Warrior… Trophy Room on the path. |
| **Combos** | Reward focus within a lesson. | +2 XP at 3 in a row, +4 at 5. |
| **Boss songs** | A unit has a climax. | The last lesson of each unit: +25 XP, crown on the path, opens the chest. |
| **Treasure chests** | A surprise at the end of each unit. | +50 XP. |
| **Pip's closet** | Self-expression, and a reason to earn XP. | 12 items by XP. |
| **Family Cup** | Siblings push each other. | Weekly XP race, resets Monday, crown for the leader. Only friendly, never shown in lessons. |
| **Streaks** | The daily habit. | 1 minute counts. Badges at 3, 7 and 30 days. |

## Guardrails

- **Never punish learning.** No hearts, no lost XP, no "fail" screens. Mistakes
  cost a little XP on that challenge, never the lesson.
- **Music first.** Every reward comes from playing the real piano; nothing can
  be bought or ground out without playing.
- **Short sessions.** Lessons are 1 to 3 minutes; the daily goal is about two
  lessons.
- **Sibling rivalry stays friendly.** The cup is weekly and resets; the
  younger kid can win with consistency.

## Next bets

1. Real-piano recordings to make the ear rock solid (everything rests on it).
2. Weekly "concert": record your best boss song and play it back for family.
3. Streak freeze earned from quests.
4. Seasonal events (holiday songs in December).

## The Arcade (replay loop)

Lessons move kids forward; the Arcade gives them a reason to sit down for
"just one more go". Both games use the real piano as the controller and only
use notes the player has already learned on the path, so they reinforce the
course instead of replacing it.

- **Note Rush**: 60 seconds, read the note, play it. Five in a row steps the
  multiplier up (×2, ×3, ×4). A wrong note resets the streak but never takes
  points away. Trains fast, fluent note reading.
- **Pip Says**: Pip plays a tune, the kid plays it back, and every round adds
  a note. One second chance per game. Trains memory and ear.
- **Hooks**: bronze, silver and gold medals; personal records with a "NEW
  RECORD!" moment; a family leaderboard with a crown; a live "Beat Alex: 340"
  target during play; XP that counts for levels, quests and the Family Cup
  (capped at 40 a game, so lessons stay the main road).
- **Quests and badges**: "Play an Arcade game", "Score 200 in Note Rush",
  "Remember 5 notes in Pip Says"; badges Insert Coin, Speed Reader, Elephant
  Memory and Record Breaker.
- The note pool grows as concepts are learned: middle C position, then the
  treble staff, the bass staff, and sharps and flats.

## Choose your teacher

When a kid makes their profile, they pick a teacher. All three teach the same course; they look and sound different:

- **Pip**, the songbird: hums all day and never misses a high note.
- **Roo**, the kangaroo: all about rhythm, keeps spare notes in the pouch.
- **Clyde**, the yeti: from the snowy mountains, huge hands, gentle touch.

The chosen buddy appears in every lesson, on the home card and path, in the closet (outfits fit all three) and in the arcade ("Roo Says"). Each has a hello line and a catchphrase that turns up among the usual praise. A kid can switch teacher any time by editing their profile. Profiles made before this keep Pip.

## The Studio: a teacher, not just a course

The home screen's main card opens the buddy's **Studio**. It works the way a real piano teacher does (rules in `PianoEar/Sources/PianoLessons/Studio.swift`, tested in `StudioTests`):

- **Weekly homework.** Each week: new lessons (up to three, or one if two pieces still need polishing), pieces to polish (2 stars in Play mode at 75%, then at full speed), two technique drills and a listening story. It is worked out from what was done *before* the week began, so it stays put during the week.
- **A daily practice plan** of about 15–20 minutes, in a teacher's order: technique warm-up, one new thing, polish this week's piece, review an old piece (spaced repetition: 1, 2, 4, 8… days), sight reading (a new piece made for the level every day), ear and theory (clap-back, playback, pitch, two theory questions), and a fun finish (their own Song Book song, or the Arcade). Items tick off as they're done.
- **The teacher's note**: a short message from the buddy about the week (practice days, homework done), in their voice.
- **Exam levels** shaped like the RCM Certificate Program: Preparatory A and B, Levels 1–3. Each has repertoire (the course's pieces at that level), technique (five-finger patterns, triads, scales and arpeggios with standard fingerings, at set speeds, judged in Play mode), ear tests and sight reading. A checklist shows readiness, and the typical months per level, so expectations are honest.
- **Mock exams**, marked like RCM on notes and rhythm: pieces 56, technique 24, ear 10, sight reading 10. 60 passes, 70 honours, 80 first-class honours, 90 with distinction. First attempts count. Passing moves the student up a level and the homework follows.

What it can't do: hear loud and soft, touch, phrasing or pedalling. A real RCM exam marks those, so a human teacher (even occasionally) is still worth having before sitting the real thing.

## Recital Prep

Kids bring the piece they're performing and the date; the buddy builds the rehearsal plan (rules in `PianoEar/Sources/PianoLessons/Recital.swift`, tested in `RecitalTests`).

- **Sections.** The piece is cut into sections of four bars (two for short pieces), named A, B, C… Each can be practised on its own, hands separately or together.
- **Stages, driven by real progress:** learn the notes (two sections a day, right hand, left hand, then together, plus a review of yesterday's), slow and steady (half speed), build the speed (75%), full speed, then performance practice. The tricky section (fewest stars at the working speed) gets 🔥 and extra work every day.
- **Performance practice.** Mock recitals start with the stage routine (stand, bow, sit, breathe), hide the helpers, don't stop for slips, and end with applause. "Start anywhere" drills begin from a different section each day, so a slip on stage never means starting over. Ready = full speed plus three good mock recitals on different days.
- **The countdown.** Days to go, a readiness ring, milestones with due dates ("Steady at half speed by Tue 9 Mar"), and an on-track / a-little-behind chip. In the last four days a mock recital is always in, at a speed the kid can control.
- **Taper.** The day before: one easy run at 75% and the breathing. On the day: one minute of calm breathing (in for 4, out for 6) and a gentle warm-up.
- **The buddy's pep talk** changes with the stage and the days left ("Slow practice is secret practice", "You're going to be great", "If you slip, keep going"). Afterwards the kid says how it went and the buddy answers (praising courage, not perfection).
- Shows on the home card ("12 days to Spring recital") and at the top of the Studio.

## My Pieces: music from a real teacher

A photo of sheet music can't be read reliably on the iPad without a big third-party model, so the app takes **MusicXML**, which sheet-music scanning apps and notation software export. Import from Files (`.musicxml`, `.xml` or compressed `.mxl`). The importer (`MusicXMLImport.swift`) keeps the piano part, merges each hand's voices into one line, strikes tied notes once, rounds timing to sixteenths, leaves out notes outside C2–C7, plays repeats once, and says what it simplified. The preview shows the score before saving. Imported pieces work everywhere a lesson does (Learn, Play, sections, Recital Prep), stay on the iPad, and are never committed to the repository (a teacher's pieces are often under copyright).

## Fix-it Missions (deliberate practice)

The app remembers where each kid slips, across everything they play (rules in `FixIt.swift`, tested in `FixItTests`).

- **Slips are recorded per bar of the piece**: wrong notes in Learn mode and lessons with the buddy, missed notes in Play mode and mock recitals. Teacher phrases and recital sections map back to the bar of the whole piece.
- **A bug** is a bar with three slips, or slips on two different days, in the last three weeks. The worst (recent slips count double) comes first.
- **The mission**: that bar (plus the bar before when it's short, since the trouble is often the move into it). The buddy can play it slowly; the kid plays it in wait mode until it goes right **three times in a row**. A slip resets the count, gently. Squashing gives 15 XP and moves it to the trophy case. Slips before the squash no longer count; new ones can reopen it.
- **Where it shows**: the top bug is in the Studio's daily plan right after the warm-up; **Bug Hunt** lists them all; badges Bug Squasher (1) and Exterminator (10).

## Piano Partners (duets)

Two players at one piano (rules in `Duets.swift`, tested in `DuetTests`). The top part is the lesson's "right hand", the bottom part its "left hand", so the ear checks both together.

- **Every hands-together song** becomes a duet: one hand each.
- **One-hand tunes in major keys** get a bottom part written by the app: I, IV or V chosen per bar to fit the tune, root on beat 1 and fifth on beat 3, kept in F2–E3. A bass note is skipped when a tune note an octave or a twelfth above it starts while it sounds (the ear's weak spot). 6/8 and minor tunes are left alone.
- **Partners**: the other kid or "a grown-up". Tap to swap who plays the top part. Step by step (wait mode) or in time (Play mode at 75%). A legend over the music shows who plays what.
- **Both players get the result** (mode "duet", 20 XP each), with the partner's name, so the screen shows duets played together and the pair's best stars. Badges Better Together (1) and Dynamic Duo (10).

## Ear Detective (play by ear)

The buddy plays the opening of a tune the kid already knows. No music and no lit keys (just the first note, to start them off). The kid finds the notes on the piano one at a time. A wrong note gets a clue: "So close, a little higher", "Warm", "Cold", or "Right note name, wrong octave".

- Ranks: Rookie (3 notes, early songs), Detective (5 notes), Inspector (8 notes, sometimes moved to a new key, so they can't play it from memory of the keys).
- Help: Hear it again, Hint (plays and lights the next note; costs a little), Show me (reveals the answer).
- Stars from wrong notes and hints; XP per note. Badges: Case Closed (1), Super Sleuth (10).
- Why: playing by ear is the skill most lessons skip, and it is what lets a kid pick out any song they love.
- Rules: `PianoLessons/EarDetective.swift`. Screen: `Detective/DetectiveView.swift`, opened from the Arcade.

## Then & Now (recordings)

Kids record themselves playing a piece. The buddy suggests a "Day 1" take of a piece they've just started, and asks for a "now" take two weeks later. **Then vs Now** plays the first take and the latest one back to back, then the buddy says how many days of practice that was. Audio is AAC in Documents/Takes and never leaves the iPad. Badges: Time Capsule, Look How Far. Rules: `PianoLessons/ThenAndNow.swift`; screen: `ThenAndNow/ThenAndNowView.swift` (Studio → Then & Now).

## Melody Maker (compose)

Pick a speed, 3 or 4 beats, 4 or 8 bars. After a one-bar visual count-in the kid plays anything along with the beat dots. The app snaps notes to half beats, makes chords of notes played together, sends notes below middle C to the left hand, and writes it out as sheet music. Name it, hear it, and save it to My Pieces, where the whole family can learn it with Learn, Play and Recital Prep. Badge: Composer. Rules: `PianoLessons/Composer.swift`; screen: `Compose/MelodyMakerView.swift` (Studio, or My Pieces → Make up my own song).

## Scan sheet music (photo to lesson)

A kid brings home a page from their teacher. A grown-up taps **My Pieces → Scan sheet music**:

1. **Photograph.** The system document camera finds the page edges and flattens it. Photos already in the library work too; Vision finds the page and corrects the angle.
2. **Read on the iPad.** `PhotoReader` (in `PianoLessons`, no third-party code) finds staves, straightens them, removes staff lines and reads note heads, stems, beams, dots, accidentals, rests, key and time signatures. On engraved test pages of all 108 lessons it gets about 85% of notes exactly right, and 100% on simple beginner pages. Phone photos are harder (about 55%).
3. **Fix-up.** The photo sits beside the music it read. Tap a note, then Higher / Lower / Octave / Shorter / Longer / Dot / Rest / Delete, add or remove chord notes, add or delete bars, and hear the bar. Bars whose beats don't add up are flagged.
4. **Ask Claude to read it.** For hard pages, one tap sends the photos to Claude (`claude-opus-5-5`, structured JSON output). This is the only feature that uses the internet. It needs the grown-up's own Anthropic API key, saved in Grown-ups and kept in the Keychain, and costs a few cents a page. Server-side fallbacks are switched on, so a declined request is retried on a fallback model automatically.
5. **Save.** The piece becomes a lesson in My Pieces: Learn, Play, Recital Prep. It stays on the iPad.

## The recital audience

Mock recitals now have a crowd: Pip, Roo and Clyde sit in the front row on red theatre seats, with the kid's own teacher in the middle. They listen quietly while the piece is played (one sways along every few on-time notes), then stand up and cheer ("Bravo!", "Encore!", "WOOO!") with confetti and a burst of applause from the speaker. The ear is deaf during the applause, so clapping never counts as notes. The applause follows the Grown-ups "Victory chimes" switch.

## Loud & Soft (dynamics)

Seven short challenges teach *p*, *mp*, *mf*, *f*, crescendo and diminuendo.
The first measures each kid's own softest and loudest touch on this piano, so
the ear judges loudness relative to that range rather than in absolute decibels
(mic level varies too much between rooms). The pets react: Clyde covers his ears
at *ff*, Pip leans in at *pp*. Dynamic marks now draw on the staff.

## Theory Workbook

A notebook page of eight questions, matched to the kid's level (Preparatory A
to Level 3): note names, writing notes on the staff, note values, time
signatures, terms and symbols, intervals, key signatures, scales and triads. A
new homework page each week, plus fresh practice pages on demand. Wrong answers
get a red-pen explanation, like a teacher marking homework.

## Report for the teacher

From Grown-ups: one page for the kids' real piano teacher. Minutes per day,
pieces worked on and how far along each is, trouble spots found and fixed, mock
recitals, theory pages and dynamics. Shared as a PDF or plain text by AirDrop or
email. Nothing is uploaded.

## Family Concert Night

Pick a date and each kid's pieces (the app suggests the most polished ones),
and it makes a running order and a printable programme. On the night, tap
"Walk on" and the performer plays to a full house of Pip, Roo and Clyde.

## Pattern Coach

**What:** the app learns *how* each kid slips, not just where, and builds practice for it.

- **Sorting slips into patterns.** Every note played is saved with what was expected and what was heard. A slip is blamed on a skill: key signature forgotten (F for F♯ in G major), other sharps and flats, hand position (the note next door), wrong octave (reading, ledger lines, bass clef), skips and leaps, chords (a dropped note), left hand, hands together, and in Play mode, rushing or dragging and evened-out dotted rhythms.
- **A model per kid.** Each skill has a mastery score (Bayesian knowledge tracing, the model tutoring systems use). Clean plays raise it, slips lower it, and old evidence fades about 2% a day. It stays on the iPad (`SkillStore`, one JSON file per player).
- **Drills made for the weak spot.** A skill becomes a *focus* after at least 2 slips in 3 weeks and under 60% mastery. Each focus gets a fresh drill every day (`coach-<skill>-<key>-<day>`): a G-major tune full of F♯s, a skips-only melody, bass-clef reading, chord changes, a dotted-rhythm piece in Play mode, and so on. Playing the drill feeds the same model, so focus eases off as the skill improves.
- **Where it shows:** the Pattern Coach screen (skill meters, focus cards with the buddy's explanation, "Practise it"), a "Coach's focus" card in the Studio, and "Patterns I've noticed" / "Going well" in the report for the real teacher.
- **Why not a neural network:** two kids produce a few thousand notes. A per-skill model is the right size for that, and it can be tested: a simulated kid who forgets F♯ gets key signatures as their focus.

## Note Sketch (Apple Pencil)

Write notes on a grand staff with the Apple Pencil. Each note is read, redrawn neatly and played.

- **Reading the ink** (`NoteSketch.recognise`, pure geometry, tested): an open loop is a whole note; an open loop with a stem is a half note; a filled head (scribbled or a dot) with a stem is a quarter; add a flag or a hooked stem for an eighth. Head and stem can be one stroke. The notehead's height gives the pitch: the grand staff is drawn so the two middle Cs meet, so every half space is one letter name. On 400 randomly wobbled synthetic notes it reads 96% right.
- **Fingers edit, the Pencil writes:** tap a note to select and hear it, slide it up or down to change the pitch, and use Shorter / Longer / Delete.
- **Fix my tune** (`TuneSmith.fix`): brings giant leaps an octave closer, shortens notes that hang over a bar line, ends on C, and holds the last note to fill the bar. Each change is explained.
- **Add harmony** (`TuneSmith.harmony`): one left-hand chord per bar from C, F, G and Am, picked to fit the tune's notes, ending on C.
- **Save** puts it in My Pieces, so it can be learned and played like any lesson.

## Skills check (placement)

A new player chooses "I'm brand new" (start at the very beginning) or "I can play a bit", which runs a 3-minute ladder of 15 short "play me this" rungs in course order: keys, five-finger, treble and bass reading, rhythm, 3/4, hands together, intervals, sharps, chords, key signatures, dotted rhythms, scales, arpeggios, minor keys. No helpers are shown: reading is part of the test. Each rung gets two tries, forgives a slip or two and slow reading, and the rhythm rungs judge long and short notes at whatever tempo the kid picks. The kid starts at the first unit they didn't prove. Earlier lessons are open and marked as known, and the Studio treats them (and levels below) as done. It never awards stars or XP. Grown-ups can redo it.

## Note Sketch: scribble marks

Real notes are hard to read from ink (filled vs hollow heads, wandering stems), so Note Sketch has a scribble alphabet, on by default: tap a dot = quarter, tick ✓ = eighth, circle = half, circle then a dot = dotted half, round twice = whole. Where the mark sits is the pitch. A guide strip shows the marks; "Real notes" switches back to the original reader.
