import Foundation
import PianoEar

// The listening teacher: turns each lesson into a short run of bite-sized
// challenges, Duolingo style. The teacher demonstrates (plays the phrase
// through the speaker while the keys light up), then listens while the kid
// plays it back on the real piano. Mistakes never end a lesson: they only
// cost a little XP.
//
// Pure logic, no audio or UI, so it is tested with `swift test`.

// MARK: - Course

/// A unit on the path: a handful of lessons with a theme.
public struct CourseUnit: Sendable, Identifiable, Equatable {
    public var id: Int
    public var title: String
    public var subtitle: String
    /// Colour name the app maps to a palette colour.
    public var colorName: String
    public var lessonIDs: [String]
    /// The stage this unit belongs to, e.g. "First Steps" or "Level 1".
    public var stage: String = ""
}

/// A stage of the course: a group of units at about one Royal Conservatory
/// level (see docs/CURRICULUM.md).
public struct CourseStage: Sendable, Identifiable, Equatable {
    public var id: String { name }
    public var name: String
    public var subtitle: String
    public var units: [CourseUnit]
}

public enum Course {
    /// The stages, from Lessons/course.json.
    public static let stages: [CourseStage] = loadStages() ?? [
        CourseStage(name: "Lessons", subtitle: "", units: makeUnits(LessonLibrary.all)),
    ]
    /// Every unit, in order.
    public static let units: [CourseUnit] = stages.flatMap(\.units)

    private struct File: Decodable {
        struct Stage: Decodable { var name: String; var subtitle: String; var units: [Unit] }
        struct Unit: Decodable { var title: String; var subtitle: String; var color: String; var lessons: [String] }
        var stages: [Stage]
    }

    static func loadStages() -> [CourseStage]? {
        guard let url = Bundle.module.url(forResource: "course", withExtension: "json", subdirectory: "Course"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        let known = Set(LessonLibrary.all.map(\.id))
        var n = 0
        return file.stages.map { s in
            CourseStage(name: s.name, subtitle: s.subtitle, units: s.units.map { u in
                n += 1
                return CourseUnit(id: n, title: u.title, subtitle: u.subtitle, colorName: u.color,
                                  lessonIDs: u.lessons.filter(known.contains), stage: s.name)
            })
        }
    }

    /// Fallback when there is no course file: five lessons per unit.
    public static func makeUnits(_ lessons: [Lesson], perUnit: Int = 5) -> [CourseUnit] {
        let sorted = lessons.sorted { $0.order < $1.order }
        var units: [CourseUnit] = []
        var index = 0
        while index < sorted.count {
            let chunk = sorted[index..<min(index + perUnit, sorted.count)]
            let n = units.count
            units.append(CourseUnit(id: n + 1, title: "Unit \(n + 1)", subtitle: "", colorName: "blue",
                                    lessonIDs: chunk.map(\.id)))
            index += perUnit
        }
        return units
    }

    public static func stage(of unit: CourseUnit) -> CourseStage? {
        stages.first { $0.units.contains(unit) }
    }

    public static func unit(containing lessonID: String) -> CourseUnit? {
        units.first { $0.lessonIDs.contains(lessonID) }
    }

    /// The last lesson of each unit is its boss song: a bigger piece that
    /// pays a bonus and guards the unit's treasure chest.
    public static func isBoss(_ lessonID: String) -> Bool {
        units.contains { $0.lessonIDs.last == lessonID }
    }
}

// MARK: - Challenges

/// One bite-sized task inside a lesson.
///
/// The order of a lesson follows how good teachers work (see
/// docs/PEDAGOGY.md): review, feel the pulse, hear it before seeing it,
/// connect the sound to the notation, chunk then chain, train the ear, play
/// with it, and finish by performing the whole piece.
public struct Challenge: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        /// A note (or chord) is shown on the staff: play it. Used for the
        /// warm-up, which reviews a note from an earlier lesson.
        case findNote
        /// Pip taps a rhythm on one key; the kid echoes it. Judged on timing.
        case rhythmEcho
        /// Pip plays a phrase; the kid copies it by ear. No notation yet:
        /// sound before symbol.
        case copyByEar
        /// Pip plays a phrase with the music showing; the kid copies it.
        case listenAndCopy
        /// Two phrases joined together (chunk, then chain).
        case putTogether
        /// Pip plays one of a few glowing keys; play the one you heard.
        case whichNote
        /// A note is shown on the staff: tap its name. No piano needed.
        case nameNote
        /// Pip plays a question; the kid makes up an answer that ends on the
        /// home note. Any answer counts.
        case improvise
        /// Spot practice: the bar that caused trouble, played `repeats` times.
        case spotPractice
        /// Play the whole piece from the music, no demo first.
        case readAndPlay
        /// Pip explains one idea (learn lessons). Shown on the keys, the
        /// staff or as a rhythm; "Hear it" plays it.
        case explain
        /// A multiple-choice question about an idea (no piano).
        case quiz
        /// Story time: who wrote the song, when, and one surprising fact.
        case story
        /// Press a key: any key in `choices` counts (empty means any key at
        /// all). For the very first minutes at a piano.
        case playAny
    }

    public var id: Int
    public var kind: Kind
    /// What to play, as a small lesson (beats start at 0). For `nameNote`
    /// it holds the single note shown on the staff; for `improvise`, Pip's
    /// question.
    public var phrase: Lesson
    /// `whichNote`: the keys that light up as candidates.
    /// `nameNote`: the MIDI notes whose names are offered as buttons.
    /// `improvise`: the keys the kid may use.
    public var choices: [Int]
    /// `whichNote` / `nameNote`: the right answer. `rhythmEcho`: the key to
    /// tap. `improvise`: the home note to end on.
    public var answer: Int?
    /// `rhythmEcho`: when each tap falls, in beats from the first.
    public var rhythm: [Double] = []
    /// `spotPractice`: how many times to play it through.
    public var repeats: Int = 1
    /// What the teacher says to introduce it.
    public var prompt: String
    /// `quiz`: the answers to choose from (`answer` is the right index).
    public var options: [String] = []
    /// `explain`: how to show the idea.
    public var show: Concept.Show = .nothing
    /// `story` (and its history `quiz`): the card it is about.
    public var storyID: String? = nil
    /// `playAny`: a nudge after a key outside `choices`.
    public var hint: String? = nil
    /// Light the next keys whatever the helper setting (before the kid
    /// can read music).
    public var followKeys = false

    public init(id: Int, kind: Kind, phrase: Lesson, choices: [Int], answer: Int?,
                rhythm: [Double] = [], repeats: Int = 1, prompt: String) {
        self.id = id; self.kind = kind; self.phrase = phrase; self.choices = choices
        self.answer = answer; self.rhythm = rhythm; self.repeats = repeats; self.prompt = prompt
    }

    /// The teacher plays it through the speaker before listening.
    public var demonstratesFirst: Bool {
        switch kind {
        case .copyByEar, .listenAndCopy, .putTogether, .whichNote, .rhythmEcho, .improvise, .spotPractice: true
        default: false
        }
    }
    /// The kid answers on the piano (not for naming, quizzes or explaining).
    public var listens: Bool { kind != .nameNote && kind != .quiz && kind != .explain && kind != .story }
    /// Judged note by note in wait mode (the others have their own rules).
    public var usesWaitMode: Bool { listens && kind != .rhythmEcho && kind != .improvise && kind != .playAny }
    /// The notation is hidden (learning by ear).
    public var hidesScore: Bool { kind == .copyByEar || kind == .rhythmEcho || kind == .improvise || kind == .playAny }
}

/// A note to play through the speaker during a demonstration.
public struct DemoNote: Sendable, Equatable {
    public var midi: Int
    /// Seconds from the start of the demo.
    public var start: Double
    public var duration: Double
    /// Index into the phrase's steps, so the app can light the right keys.
    public var step: Int

    public init(midi: Int, start: Double, duration: Double, step: Int) {
        self.midi = midi; self.start = start; self.duration = duration; self.step = step
    }
}

public enum Teacher {

    /// The challenges for one lesson, in order. Deterministic: the same
    /// lesson always gives the same run (so it can be tested and tuned).
    /// `previous` is the lesson before it on the path, for the review warm-up.
    public static func challenges(for lesson: Lesson, previous: Lesson? = nil) -> [Challenge] {
        let previous = previous ?? previousLesson(before: lesson)
        var run: [Challenge]
        switch lesson.lessonKind {
        case .learn:
            if let concept = Concepts.concept(lesson.concept) { run = learn(lesson, concept: concept) }
            else { run = song(lesson, previous: previous) }
        case .practice:
            run = practice(lesson, concept: Concepts.concept(lesson.concept), previous: previous)
        case .song:
            run = song(lesson, previous: previous)
        }
        // Before the staff is taught, "read the music" means "follow the
        // lit keys": the keys always light up and the words say so.
        if beforeStaff(lesson) {
            for i in run.indices where run[i].kind == .readAndPlay {
                run[i].followKeys = true
                run[i].prompt = "Showtime! Play the whole thing yourself: follow the keys as they light up."
            }
        }
        return run
    }

    /// True for lessons on the path before "The Treble Staff": the kid can't
    /// read music yet.
    public static func beforeStaff(_ lesson: Lesson) -> Bool {
        let ids = Course.units.flatMap(\.lessonIDs)
        guard let i = ids.firstIndex(of: lesson.id), let staff = ids.firstIndex(of: "learn-treble-staff") else { return false }
        return i < staff
    }

    /// The lesson before this one on the path (for review).
    public static func previousLesson(before lesson: Lesson) -> Lesson? {
        let ids = Course.units.flatMap(\.lessonIDs)
        if let i = ids.firstIndex(of: lesson.id), i > 0 {
            return LessonLibrary.all.first { $0.id == ids[i - 1] }
        }
        return LessonLibrary.all.first { $0.order == lesson.order - 1 }
    }

    /// Concepts taught before this lesson, oldest first (for spaced review).
    static func earlierConcepts(than lesson: Lesson) -> [Concept] {
        let ids = Course.units.flatMap(\.lessonIDs)
        guard let i = ids.firstIndex(of: lesson.id) else { return [] }
        let byID = Dictionary(LessonLibrary.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen: [String] = []
        for id in ids[..<i] {
            if let l = byID[id], l.lessonKind == .learn, let c = l.concept, !seen.contains(c) { seen.append(c) }
        }
        return seen.compactMap { Concepts.concept($0) }
    }

    // MARK: Learn: explain, then check, one idea at a time

    static func learn(_ lesson: Lesson, concept: Concept) -> [Challenge] {
        var out: [Challenge] = []
        func add(_ c: Challenge) { var c = c; c.id = out.count; out.append(c) }
        for step in concept.steps {
            switch step {
            case .explain(let text, let show):
                var c = Challenge(id: 0, kind: .explain, phrase: staffPhrase(lesson, show: show), choices: [],
                                  answer: nil, prompt: text)
                c.show = show
                if case .keys(let keys) = show { c.choices = keys }
                if case .rhythm(let beats, let key) = show { c.rhythm = beats; c.answer = key }
                add(c)
            case .find(let notes, let text):
                add(Challenge(id: 0, kind: .findNote, phrase: single(lesson, notes: notes.sorted(), hand: notes.min()! < 60 ? .left : .right),
                              choices: [], answer: nil, prompt: text))
            case .name(let note, let choices, let text):
                add(Challenge(id: 0, kind: .nameNote, phrase: single(lesson, notes: [note], hand: note < 60 ? .left : .right),
                              choices: choices, answer: note, prompt: text))
            case .ear(let choices, let answer, let text):
                add(Challenge(id: 0, kind: .whichNote, phrase: single(lesson, notes: [answer], hand: answer < 60 ? .left : .right),
                              choices: choices, answer: answer, prompt: text))
            case .echo(let beats, let key, let text):
                add(Challenge(id: 0, kind: .rhythmEcho, phrase: single(lesson, notes: [key], hand: key < 60 ? .left : .right),
                              choices: [], answer: key, rhythm: beats, prompt: text))
            case .quiz(let question, let options, let answer):
                var c = Challenge(id: 0, kind: .quiz, phrase: lesson, choices: [], answer: answer, prompt: question)
                c.options = options
                add(c)
            case .anyKey(let keys, let text, let hint):
                var c = Challenge(id: 0, kind: .playAny, phrase: single(lesson, notes: [60], hand: .right),
                                  choices: keys, answer: nil, prompt: text)
                c.hint = hint
                add(c)
            }
        }
        guard !lesson.events.isEmpty else { return out }
        // Before the kid can read music, finish by copying: watch the keys
        // light up, then play the same.
        if !concept.readsMusic {
            add(Challenge(id: 0, kind: .listenAndCopy, phrase: lesson, choices: [], answer: nil,
                          prompt: "Let's make music! Watch the keys light up as I play, then play the same keys."))
            return out
        }
        // Then use it in a little piece: hear it with the music, then read it.
        let phrases = Self.phrases(of: lesson)
        if phrases.count > 1, let a = phrases.first {
            add(Challenge(id: 0, kind: .listenAndCopy, phrase: a, choices: [], answer: nil,
                          prompt: "Now let's use it. Watch the music while I play."))
        }
        add(Challenge(id: 0, kind: .readAndPlay, phrase: lesson, choices: [], answer: nil,
                      prompt: "Your turn: read it and play it."))
        return out
    }

    /// The notes of an `explain` card as a small phrase for the staff.
    static func staffPhrase(_ lesson: Lesson, show: Concept.Show) -> Lesson {
        guard case .staff(let notes) = show, !notes.isEmpty else { return lesson }
        var p = lesson
        p.timeSignature = [4, 4]
        let hand: Hand = notes.max()! < 60 ? .left : .right
        var events = notes.enumerated().map { i, n in LessonEvent(beat: Double(i), duration: 1, notes: [n], hand: hand) }
        while events.count % 4 != 0 { events.append(LessonEvent(beat: Double(events.count), duration: 1, notes: [], hand: hand)) }
        p.events = events
        p.hands = hand
        return p
    }

    // MARK: Practice: varied, quick reps, plus review

    static func practice(_ lesson: Lesson, concept: Concept?, previous: Lesson?) -> [Challenge] {
        var rng = LessonRandom(seed: UInt64(lesson.order) &* 2_654_435_761 &+ 29)
        var drills: [Challenge] = []
        let singles = singleNotes(in: lesson)
        let drill = concept?.drill ?? Concept.Drill()
        let pool = drill.notes.isEmpty ? singles : drill.notes
        func hand(_ n: Int) -> Hand { n < 60 ? .left : .right }

        // Find notes on the piano (two different ones).
        for n in pool.shuffled(using: &rng).prefix(2) {
            drills.append(Challenge(id: 0, kind: .findNote, phrase: single(lesson, notes: [n], hand: hand(n)),
                                    choices: [], answer: nil, prompt: "Quick! Find this one."))
        }
        // Name notes on the staff.
        for n in pool.shuffled(using: &rng).prefix(2) {
            drills.append(Challenge(id: 0, kind: .nameNote, phrase: single(lesson, notes: [n], hand: hand(n)),
                                    choices: nameChoices(for: n, rng: &rng), answer: n, prompt: "Name it!"))
        }
        // Rhythm.
        if let r = drill.rhythms.randomElement(using: &rng) ?? rhythm(of: lesson)?.0 {
            let key = pool.first ?? 60
            drills.append(Challenge(id: 0, kind: .rhythmEcho, phrase: single(lesson, notes: [key], hand: hand(key)),
                                    choices: [], answer: key, rhythm: r, prompt: "Echo my rhythm on \(letter(key))."))
        }
        // Ear.
        if let set = drill.earSets.randomElement(using: &rng), let answer = set.randomElement(using: &rng) {
            drills.append(Challenge(id: 0, kind: .whichNote, phrase: single(lesson, notes: [answer], hand: hand(answer)),
                                    choices: set, answer: answer, prompt: "Ears on! Which one did I play?"))
        } else if let (choices, answer) = earChoices(from: singles, unit: 0, rng: &rng) {
            drills.append(Challenge(id: 0, kind: .whichNote, phrase: single(lesson, notes: [answer], hand: hand(answer)),
                                    choices: choices, answer: answer, prompt: "Ears on! Which one did I play?"))
        }
        // A question on this idea, and one on an older idea (spaced review).
        if let q = drill.quizzes.randomElement(using: &rng) {
            var c = Challenge(id: 0, kind: .quiz, phrase: lesson, choices: [], answer: q.2, prompt: q.0)
            c.options = q.1
            drills.append(c)
        }
        let older = earlierConcepts(than: lesson).filter { $0.id != concept?.id }
        if let old = older.dropLast().randomElement(using: &rng) ?? older.last {
            if let q = old.drill.quizzes.randomElement(using: &rng) {
                var c = Challenge(id: 0, kind: .quiz, phrase: lesson, choices: [], answer: q.2,
                                  prompt: "Remember \(old.title.lowercased())? \(q.0)")
                c.options = q.1
                drills.append(c)
            } else if let n = old.drill.notes.randomElement(using: &rng) {
                drills.append(Challenge(id: 0, kind: .nameNote, phrase: single(lesson, notes: [n], hand: hand(n)),
                                        choices: nameChoices(for: n, rng: &rng), answer: n,
                                        prompt: "From \(old.title.lowercased()): name this note."))
            }
        }
        // Interleave: never the same kind twice in a row (the warm-up, a
        // findNote, comes first). Try a few shuffles; keep the first that works.
        func spacedOut(_ list: [Challenge]) -> Bool {
            var last: Challenge.Kind = .findNote
            for c in list { if c.kind == last { return false }; last = c.kind }
            return true
        }
        for _ in 0..<200 {
            drills.shuffle(using: &rng)
            if spacedOut(drills) { break }
        }

        var out: [Challenge] = []
        func add(_ c: Challenge) { var c = c; c.id = out.count; out.append(c) }
        // Warm-up from the lesson before.
        if let prev = previous, let n = singleNotes(in: prev).first(where: { !pool.contains($0) }) ?? singleNotes(in: prev).first {
            add(Challenge(id: 0, kind: .findNote, phrase: single(lesson, notes: [n], hand: hand(n)),
                          choices: [], answer: nil, prompt: "Warm-up from last time! Can you still find this one?"))
        }
        drills.forEach(add)
        // Finish with the exercise: hear a bit by ear, then read it all.
        if let a = phrases(of: lesson).first, phrases(of: lesson).count > 1 {
            add(Challenge(id: 0, kind: .copyByEar, phrase: a, choices: [], answer: nil, prompt: "Ears only: copy me."))
        }
        add(Challenge(id: 0, kind: .readAndPlay, phrase: lesson, choices: [], answer: nil,
                      prompt: "Last one: play the exercise from the music."))
        return out
    }

    // MARK: Song: hear it, chunk it, read it, own it

    static func song(_ lesson: Lesson, previous: Lesson?) -> [Challenge] {
        var rng = LessonRandom(seed: UInt64(lesson.order) &* 2_654_435_761 &+ 17)
        var out: [Challenge] = []
        func add(_ kind: Challenge.Kind, _ phrase: Lesson, choices: [Int] = [], answer: Int? = nil,
                 rhythm: [Double] = [], prompt: String) {
            out.append(Challenge(id: out.count, kind: kind, phrase: phrase, choices: choices,
                                 answer: answer, rhythm: rhythm, prompt: prompt))
        }

        let steps = WaitModeSession.steps(for: lesson)
        guard let first = steps.first else { return [] }
        let phrases = Self.phrases(of: lesson)
        let singles = singleNotes(in: lesson)

        // 1. Review warm-up (spaced repetition): a note from the last lesson
        //    that this one does not lean on, else this lesson's first note.
        let oldNotes = previous.map { singleNotes(in: $0) } ?? []
        if let review = oldNotes.first(where: { !singles.prefix(2).contains($0) }) ?? oldNotes.first {
            add(.findNote, single(lesson, notes: [review], hand: review < 60 ? .left : .right),
                prompt: "Warm-up from last time! Can you still find this one?")
        } else {
            add(.findNote, single(lesson, notes: Array(first.notes).sorted(), hand: handOf(first, in: lesson)),
                prompt: first.notes.count > 1 ? "Warm-up! Find this chord and play it." : "Warm-up! Find this note and play it.")
        }

        // Story time: who made this music, and one surprising fact.
        let story = MusicHistory.story(forLesson: lesson.id)
        if let story {
            var c = Challenge(id: out.count, kind: .story, phrase: lesson, choices: [], answer: nil,
                              prompt: story.facts.first ?? story.name)
            c.storyID = story.id
            out.append(c)
        }

        // 2. Feel the pulse: echo the opening rhythm on one key.
        if let (beats, key) = rhythm(of: lesson) {
            add(.rhythmEcho, single(lesson, notes: [key], hand: key < 60 ? .left : .right),
                answer: key, rhythm: beats,
                prompt: "Rhythm time! Listen to my beat, then tap it back on \(Teacher.letter(key)).")
        }

        // 3. Sound before symbol: copy the first phrase by ear.
        if let a = phrases.first {
            add(.copyByEar, a, prompt: "No music yet, just ears. Listen, then copy me.")
        }

        // 4. Name a note from the piece (connects sound to symbol).
        if let target = singles.randomElement(using: &rng) {
            let choices = nameChoices(for: target, rng: &rng)
            add(.nameNote, single(lesson, notes: [target], hand: target < 60 ? .left : .right),
                choices: choices, answer: target, prompt: "Here's how one of those notes looks. What's it called?")
        }

        // 5. The next phrase, now with the music showing.
        if phrases.count > 1 {
            add(.listenAndCopy, phrases[1], prompt: "Now with the music! Watch the notes while I play.")
        }

        // 6. Ear training.
        if let (choices, answer) = earChoices(from: singles, unit: (lesson.order - 1) / 5, rng: &rng) {
            add(.whichNote, single(lesson, notes: [answer], hand: answer < 60 ? .left : .right),
                choices: choices, answer: answer,
                prompt: "Ears on! I'll play one of the glowing keys. Which one was it?")
        }

        // 7. Chunk, then chain: the first two phrases joined.
        if phrases.count > 2, let joined = join(phrases[0], phrases[1], of: lesson) {
            add(.putTogether, joined, prompt: "Let's glue those two bits together.")
        }

        // 8. Play with it: a question-and-answer duet (every other lesson,
        //    once the kid has a few notes to play with).
        if lesson.order % 2 == 0, let (question, allowed, home) = improvisation(for: lesson) {
            add(.improvise, question, choices: allowed, answer: home,
                prompt: "Duet time! I'll ask a musical question. Answer with any glowing keys and finish on \(Teacher.letter(home)).")
        }

        // Remember the story? One quick question (retrieval practice).
        if let story {
            var c = Challenge(id: out.count, kind: .quiz, phrase: lesson, choices: [], answer: story.answer,
                              prompt: story.question)
            c.options = story.options
            c.storyID = story.id
            out.append(c)
        }

        // 9. Perform the whole piece from the music.
        add(.readAndPlay, lesson, prompt: phrases.count > 1
            ? "Showtime! The whole piece, reading the music."
            : "Showtime! Play it from the music.")
        return out
    }

    /// The opening rhythm: when the notes of the first bar or two fall
    /// (in beats from the first), played on the lesson's main note. At
    /// least three taps and at least two different note lengths when the
    /// music has them.
    public static func rhythm(of lesson: Lesson) -> ([Double], Int)? {
        let steps = WaitModeSession.steps(for: lesson)
        guard let key = singleNotes(in: lesson).first, steps.count >= 3 else { return nil }
        let bpb = lesson.beatsPerBar
        var beats = steps.filter { $0.beat < bpb - 1e-9 }.map(\.beat)
        if beats.count < 3 { beats = steps.filter { $0.beat < 2 * bpb - 1e-9 }.map(\.beat) }
        if beats.count < 3 { beats = Array(steps.prefix(3).map(\.beat)) }
        beats = Array(beats.prefix(6))
        guard let first = beats.first else { return nil }
        return (beats.map { $0 - first }, key)
    }

    /// Two phrases as one (they follow each other in the piece).
    static func join(_ a: Lesson, _ b: Lesson, of lesson: Lesson) -> Lesson? {
        let start = beatOffset(of: a)
        let bEnd = beatOffset(of: b) + b.lengthInBeats
        let piece = slice(lesson, from: start, to: bEnd + 1e-6)
        return WaitModeSession.steps(for: piece).isEmpty ? nil : piece
    }

    /// Pip's musical question (the first phrase's notes, made into a short
    /// tune that ends away from home), the keys the kid may answer with,
    /// and the home note to finish on.
    static func improvisation(for lesson: Lesson) -> (Lesson, [Int], Int)? {
        let singles = singleNotes(in: lesson)
        guard singles.count >= 3 else { return nil }
        let allowed = singles.sorted()
        // Home: the lowest note of the last thing played in the piece's main
        // hand. Most beginner tunes end on their home note.
        let lastSingle = lesson.events.last { $0.notes.count == 1 }?.notes.first
        let home = lastSingle ?? allowed[0]
        // Question: walk up from home and stop on a "leaning" note.
        let up = allowed.filter { $0 >= home }
        let tune = Array((up.count >= 3 ? up : allowed).prefix(4))
        var question = lesson
        question.id = "\(lesson.id)?question"
        let hand: Hand = home < 60 ? .left : .right
        var events = tune.enumerated().map { LessonEvent(beat: Double($0.offset), duration: 1, notes: [$0.element], hand: hand) }
        // Fill the bar if the tune is shorter than it.
        let bar = lesson.beatsPerBar
        let used = Double(events.count)
        if used > bar { events = Array(events.prefix(Int(bar))) }   // 7/8: keep 3 beats…
        events += restFill(from: Double(events.count), to: bar, hand: hand)   // …and rest the half beat left
        question.events = events
        return (question, allowed, home)
    }

    /// Spot practice: the bar holding step `stepIndex` of `phrase` (and the
    /// next bar, when the trouble is the jump into it).
    public static func spot(in phrase: Lesson, aroundStep stepIndex: Int) -> Lesson? {
        let steps = WaitModeSession.steps(for: phrase)
        guard steps.indices.contains(stepIndex) else { return nil }
        let bpb = phrase.beatsPerBar
        let bar = (steps[stepIndex].beat / bpb).rounded(.down)
        var from = bar * bpb
        // A miss on the first note of a bar is usually the move into it:
        // include the bar before.
        if abs(steps[stepIndex].beat - from) < 1e-9, bar > 0 { from -= bpb }
        let to = from + 2 * bpb
        let piece = slice(phrase, from: from, to: min(to, max(phrase.lengthInBeats, from + bpb)) + 1e-6)
        let count = WaitModeSession.steps(for: piece).count
        guard count >= 2 else { return nil }
        var spot = piece
        spot.id = "\(phrase.id)!spot\(stepIndex)"
        return spot
    }

    /// Splits a lesson into phrases of about two bars, each at least three
    /// notes long (shorter ones join the next).
    public static func phrases(of lesson: Lesson, barsPerPhrase: Int = 2) -> [Lesson] {
        let bpb = lesson.beatsPerBar
        let bars = max(1, lesson.barCount)
        var out: [Lesson] = []
        var startBar = 0
        while startBar < bars {
            var endBar = min(bars, startBar + barsPerPhrase)
            var piece = slice(lesson, from: Double(startBar) * bpb, to: Double(endBar) * bpb)
            while WaitModeSession.steps(for: piece).count < 3 && endBar < bars {
                endBar += 1
                piece = slice(lesson, from: Double(startBar) * bpb, to: Double(endBar) * bpb)
            }
            if !WaitModeSession.steps(for: piece).isEmpty { out.append(piece) }
            startBar = endBar
        }
        // A short last phrase joins the one before it.
        if out.count > 1, let last = out.last, WaitModeSession.steps(for: last).count < 3 {
            out.removeLast()
            let prev = out.removeLast()
            out.append(slice(lesson, from: beatOffset(of: prev), to: lesson.lengthInBeats + 1))
        }
        return out
    }

    /// The events of `lesson` between two beats (whole bars), moved to start at 0.
    static func slice(_ lesson: Lesson, from start: Double, to end: Double) -> Lesson {
        var piece = lesson
        piece.events = lesson.events
            .filter { $0.beat >= start - 1e-9 && $0.beat < end - 1e-9 }
            .map { var e = $0; e.beat -= start; return e }
        piece.id = "\(lesson.id)@\(start)"
        piece.summary = String(start)   // remembers where it came from
        return piece
    }

    static func beatOffset(of piece: Lesson) -> Double { Double(piece.summary) ?? 0 }

    /// A one-bar lesson holding a single note or chord.
    static func single(_ lesson: Lesson, notes: [Int], hand: Hand) -> Lesson {
        var piece = lesson
        piece.id = "\(lesson.id)#\(notes.map(String.init).joined(separator: "-"))"
        let bar = lesson.beatsPerBar
        let duration: Double = Lesson.drawableDurations.contains(bar) ? bar : 2
        var events = [LessonEvent(beat: 0, duration: duration, notes: notes, hand: hand)]
        events += restFill(from: duration, to: bar, hand: hand)
        piece.events = events
        return piece
    }

    /// Rests from `start` to `end` in lengths the staff can draw (a 2.5-beat
    /// gap in 9/8 becomes a half rest plus an eighth, not one odd rest).
    static func restFill(from start: Double, to end: Double, hand: Hand) -> [LessonEvent] {
        var out: [LessonEvent] = []
        var b = start
        while end - b > 1e-9 {
            let d = MusicXMLImport.largestDrawable(atMost: end - b)
            out.append(LessonEvent(beat: b, duration: d, notes: [], hand: hand))
            b += d
        }
        return out
    }

    static func handOf(_ step: LessonStep, in lesson: Lesson) -> Hand {
        step.eventIndexes.first.map { lesson.events[$0].hand } ?? .right
    }

    /// Distinct notes played on their own in the lesson, most used first.
    static func singleNotes(in lesson: Lesson) -> [Int] {
        var counts: [Int: Int] = [:]
        for e in lesson.events where e.notes.count == 1 { counts[e.notes[0], default: 0] += 1 }
        if counts.isEmpty { for e in lesson.events { for n in e.notes { counts[n, default: 0] += 1 } } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// "C", "F#", "Bb": the name without the octave.
    public static func letter(_ midi: Int, preferFlats: Bool = false) -> String {
        String(Piano.name(midi, preferFlats: preferFlats).prefix { !$0.isNumber && $0 != "-" })
    }

    /// Three different note names (letters), one of them right.
    static func nameChoices(for target: Int, rng: inout LessonRandom) -> [Int] {
        // Neighbouring white keys make good wrong answers.
        let whites = (target - 7...target + 7).filter { !Piano.isBlack($0) && $0 != target }
        var wrong = whites.filter { Teacher.letter($0) != Teacher.letter(target) }
        wrong.shuffle(using: &rng)
        var picked: [Int] = []
        for n in wrong where !picked.contains(where: { Teacher.letter($0) == Teacher.letter(n) }) {
            picked.append(n)
            if picked.count == 2 { break }
        }
        var choices = picked + [target]
        choices.shuffle(using: &rng)
        return choices
    }

    /// Two candidates in the first unit, three later; at least two
    /// semitones apart so they are easy to tell apart by ear.
    static func earChoices(from singles: [Int], unit: Int, rng: inout LessonRandom) -> ([Int], Int)? {
        let want = unit == 0 ? 2 : 3
        var pool: [Int] = []
        // Never an octave or octave-plus-fifth apart: those share harmonics,
        // so the ear could not tell a wrong answer from a right one.
        func distinct(_ a: Int, _ b: Int) -> Bool { abs(a - b) >= 2 && ![12, 19, 24].contains(abs(a - b)) }
        for n in singles where pool.allSatisfy({ distinct($0, n) }) { pool.append(n) }
        // Too few notes in the piece (lesson 1 is all Cs): borrow friendly ones.
        let base = singles.first ?? 60
        for extra in [base + 4, base + 7, base - 3, base + 2] where pool.count < want {
            if pool.allSatisfy({ distinct($0, extra) }) { pool.append(extra) }
        }
        guard pool.count >= 2 else { return nil }
        var choices = Array(pool.prefix(want))
        choices.sort()
        guard let answer = choices.randomElement(using: &rng) else { return nil }
        return (choices, answer)
    }

    /// What Pip plays for an explain card: the keys one after another, the
    /// staff notes as a phrase, or the rhythm.
    public static func demo(explaining c: Challenge, tempo: Double) -> [DemoNote] {
        switch c.show {
        case .keys(let keys):
            return keys.enumerated().map { DemoNote(midi: $0.element, start: Double($0.offset) * 0.45, duration: 0.5, step: $0.offset) }
        case .staff:
            return demo(of: c.phrase)
        case .rhythm(let beats, let key):
            return demo(rhythm: beats, key: key, tempo: tempo)
        case .nothing:
            return []
        }
    }

    /// The rhythm demonstration: taps on one key.
    public static func demo(rhythm beats: [Double], key: Int, tempo: Double, tempoScale: Double = 0.85) -> [DemoNote] {
        let secondsPerBeat = 60 / (max(40, min(tempo, 100)) * tempoScale)
        return beats.enumerated().map { i, b in
            DemoNote(midi: key, start: b * secondsPerBeat, duration: 0.22, step: i)
        }
    }

    /// The demonstration: each step of the phrase at a gentle tempo.
    /// `tempoScale` below 1 slows it down.
    public static func demo(of phrase: Lesson, tempoScale: Double = 0.85) -> [DemoNote] {
        let bpm = max(40, min(phrase.tempo, 100)) * tempoScale
        let secondsPerBeat = 60 / bpm
        let steps = WaitModeSession.steps(for: phrase)
        var out: [DemoNote] = []
        for (i, step) in steps.enumerated() {
            for index in step.eventIndexes {
                let e = phrase.events[index]
                for n in e.notes {
                    out.append(DemoNote(midi: n, start: step.beat * secondsPerBeat,
                                        duration: max(0.25, e.duration * secondsPerBeat * 0.92), step: i))
                }
            }
        }
        return out
    }
}

// MARK: - XP and stars

public enum XP {
    /// Points for one challenge. Mistakes and help cost a little; never below 2.
    public static func forChallenge(mistakes: Int, usedHelp: Bool) -> Int {
        if usedHelp { return 3 }
        return max(4, 10 - 2 * mistakes)
    }
    /// Extra points for doing challenges first time in a row: +2 from the
    /// third in a row, +4 from the fifth.
    public static func comboBonus(_ combo: Int) -> Int {
        combo >= 5 ? 4 : (combo >= 3 ? 2 : 0)
    }
    /// Finishing a lesson.
    public static let lessonBonus = 10
    /// No mistakes at all.
    public static let perfectBonus = 5
    /// Beating a unit's boss song.
    public static let bossBonus = 25
    /// Reading a new idea in a learn lesson.
    public static let forExplain = 3
    /// The default daily goal.
    public static let dailyGoal = 50

    /// Total for a lesson, bonuses included.
    public static func total(perChallenge: [Int], mistakes: Int, usedHelp: Bool) -> Int {
        perChallenge.reduce(0, +) + lessonBonus + (mistakes == 0 && !usedHelp ? perfectBonus : 0)
    }

    /// 1 to 3 stars from the share of challenges done first time.
    public static func stars(cleanChallenges: Int, of count: Int) -> Int {
        guard count > 0 else { return 3 }
        let share = Double(cleanChallenges) / Double(count)
        if share >= 0.85 { return 3 }
        if share >= 0.6 { return 2 }
        return 1
    }
}

// MARK: - A lesson run

/// Keeps score while the kid works through a lesson's challenges.
public struct TeacherRun: Sendable {
    public let lesson: Lesson
    public private(set) var challenges: [Challenge]
    public private(set) var index = 0
    public private(set) var xpEarned: [Int] = []
    public private(set) var mistakes = 0
    public private(set) var usedHelp = false
    public private(set) var cleanChallenges = 0

    private var currentMistakes = 0
    private var currentHelp = false

    public init(lesson: Lesson) {
        self.lesson = lesson
        self.challenges = Teacher.challenges(for: lesson)
    }

    /// A custom run (the Studio's ear and theory drills).
    public init(lesson: Lesson, challenges: [Challenge]) {
        self.lesson = lesson
        self.challenges = challenges
    }

    /// Adds a challenge right after the current one (spot practice). Call
    /// it after `complete()` to make it the next thing to do.
    public mutating func insertNext(_ challenge: Challenge) {
        var c = challenge
        c.id = (challenges.map(\.id).max() ?? 0) + 1
        challenges.insert(c, at: min(index, challenges.count))
    }

    public var current: Challenge? { index < challenges.count ? challenges[index] : nil }
    public var isFinished: Bool { index >= challenges.count }
    /// 0...1 for the progress bar.
    public var progress: Double { challenges.isEmpty ? 1 : Double(index) / Double(challenges.count) }

    public mutating func noteMistake() { currentMistakes += 1; mistakes += 1 }
    public mutating func noteHelp() { currentHelp = true; usedHelp = true }

    /// Challenges done first time in a row, right now.
    public private(set) var combo = 0
    /// Longest run of first-time challenges in this lesson.
    public private(set) var bestCombo = 0

    /// The current challenge is done. Returns the XP it earned (combo
    /// bonus included).
    @discardableResult
    public mutating func complete() -> Int {
        guard !isFinished else { return 0 }
        if challenges[index].kind == .explain || challenges[index].kind == .story {
            // Reading an idea is worth a little; it doesn't touch the combo.
            cleanChallenges += 1
            xpEarned.append(XP.forExplain)
            currentMistakes = 0
            currentHelp = false
            index += 1
            return XP.forExplain
        }
        var xp = XP.forChallenge(mistakes: currentMistakes, usedHelp: currentHelp)
        if currentMistakes == 0 && !currentHelp {
            cleanChallenges += 1
            combo += 1
            bestCombo = max(bestCombo, combo)
            xp += XP.comboBonus(combo)
        } else {
            combo = 0
        }
        xpEarned.append(xp)
        currentMistakes = 0
        currentHelp = false
        index += 1
        return xp
    }

    public var totalXP: Int {
        XP.total(perChallenge: xpEarned, mistakes: mistakes, usedHelp: usedHelp)
            + (Course.isBoss(lesson.id) && isFinished ? XP.bossBonus : 0)
    }
    public var stars: Int { XP.stars(cleanChallenges: cleanChallenges, of: challenges.count) }
    public var accuracy: Double { challenges.isEmpty ? 1 : Double(cleanChallenges) / Double(challenges.count) }
}

// MARK: - What the teacher says

public enum TeacherLines {
    public static let praise = [
        "Nailed it!", "Yes! That's it.", "Beautiful.", "Perfect!", "You've got good ears.",
        "Spot on!", "Lovely playing.", "Exactly right.", "Ooh, nice.", "That sounded great!",
    ]
    public static let afterMistake = [
        "Got there! Nice work.", "There it is!", "You figured it out.", "That's the one!",
    ]
    public static let tryAgain = [
        "Not quite. Have another go.", "Close! Try again.", "Hmm, listen once more?",
        "Almost. You can do it.", "Try that again, nice and slow.",
    ]
    public static let tips = [
        "Tip: curve your fingers like you're holding a ball.",
        "Tip: keep your wrist loose and level.",
        "Tip: say the note names out loud as you play.",
        "Tip: slow is smooth, smooth is fast.",
        "Tip: your thumb is finger 1, your pinky is 5.",
    ]

    /// A line picked by a counter, so it changes but tests stay stable.
    public static func pick(_ lines: [String], _ n: Int) -> String {
        lines.isEmpty ? "" : lines[((n % lines.count) + lines.count) % lines.count]
    }

    public static func heard(_ notes: Set<Int>) -> String {
        let names = notes.sorted().map { Piano.name($0) }.joined(separator: " and ")
        return names.isEmpty ? "" : "I heard \(names)."
    }
}

/// SplitMix64 for choosing challenges (PianoSynth's generator is not
/// available to the app).
public struct LessonRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
