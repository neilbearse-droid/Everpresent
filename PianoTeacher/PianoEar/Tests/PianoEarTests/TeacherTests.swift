import Foundation
import Testing
@testable import PianoEar
import PianoSynth
@testable import PianoLessons

/// The listening teacher: every lesson turns into a sensible run of
/// challenges, the teacher's demonstrations are in tune (the ear hears them
/// as the right notes), and a kid copying them gets through.
struct TeacherTests {
    static let ids = LessonLibrary.all.map(\.id)
    static func lesson(_ id: String) -> Lesson { LessonLibrary.all.first { $0.id == id }! }

    @Test(arguments: ids)
    func everyLessonMakesAGoodRun(_ id: String) {
        let lesson = Self.lesson(id)
        let run = Teacher.challenges(for: lesson)
        switch lesson.lessonKind {
        case .song:
            #expect((5...11).contains(run.count), "\(id): \(run.count) challenges")
            #expect(run.first?.kind == .findNote)
        case .practice:
            #expect((7...11).contains(run.count), "\(id): \(run.count) challenges")
            #expect(run.first?.kind == .findNote)
        case .learn:
            // Explain first; every check comes after something was explained.
            // The very first lesson is longer: it starts from zero.
            #expect((6...(id == "learn-hello-piano" ? 14 : 12)).contains(run.count), "\(id): \(run.count) challenges")
            #expect(run.first?.kind == .explain)
            #expect(run.filter { $0.kind == .explain }.count >= 2)
        }
        // Before the staff is taught, the lesson ends by copying lit keys.
        let reads = lesson.lessonKind != .learn || (Concepts.concept(lesson.concept)?.readsMusic ?? true)
        #expect(run.last?.kind == (reads ? .readAndPlay : .listenAndCopy), "\(id)")
        // Nothing asks to read music before reading is taught.
        if Teacher.beforeStaff(lesson) {
            let asksToRead = run.contains { $0.prompt.lowercased().contains("from the music") || $0.prompt.lowercased().contains("read") }
            #expect(!asksToRead, "\(id)")
            let follows = run.filter { $0.kind == .readAndPlay }.allSatisfy { $0.followKeys }
            #expect(follows, "\(id)")
        }
        #expect(run.map(\.id) == Array(0..<run.count))
        // Never two of the same kind in a row in songs and practice: it
        // should feel varied. (Learn lessons follow the concept's steps.)
        if lesson.lessonKind != .learn {
            for (a, b) in zip(run, run.dropFirst()) { #expect(a.kind != b.kind, "\(id): two \(a.kind) in a row") }
        }
        for c in run {
            #expect(!WaitModeSession.steps(for: c.phrase).isEmpty, "\(id): challenge \(c.id) has nothing to play")
            switch c.kind {
            case .nameNote:
                let answer = try! #require(c.answer)
                #expect((2...3).contains(c.choices.count) && c.choices.contains(answer))
                #expect(Set(c.choices.map { Teacher.letter($0) }).count == c.choices.count, "\(id): repeated note names \(c.choices)")
            case .quiz:
                let answer = try! #require(c.answer)
                #expect(c.options.indices.contains(answer) && c.options.count >= 2 && Set(c.options).count == c.options.count)
            case .whichNote:
                let answer = try! #require(c.answer)
                #expect(c.choices.contains(answer) && (2...3).contains(c.choices.count))
                for a in c.choices { for b in c.choices where a < b {
                    // Semitones only where the semitone is the point (major/minor, sharps).
                    #expect(b - a >= (lesson.lessonKind == .song ? 2 : 1) && ![12, 19, 24].contains(b - a), "\(id): choices \(c.choices) are too alike")
                } }
                #expect(WaitModeSession.steps(for: c.phrase).map(\.notes) == [[answer]])
            default: break
            }
        }
    }

    @Test(arguments: ids)
    func phrasesCoverTheWholePiece(_ id: String) {
        let lesson = Self.lesson(id)
        let phrases = Teacher.phrases(of: lesson)
        let all = phrases.flatMap { WaitModeSession.steps(for: $0).map(\.notes) }
        #expect(all == WaitModeSession.steps(for: lesson).map(\.notes))
        for p in phrases.dropLast() { #expect(WaitModeSession.steps(for: p).count >= 3) }
        for p in phrases { #expect(p.events.allSatisfy { $0.beat >= 0 }) }
    }

    @Test func demoTimingFollowsTheMusic() {
        let lesson = Self.lesson("04-hot-cross-buns")
        let phrase = Teacher.phrases(of: lesson)[0]
        let demo = Teacher.demo(of: phrase, tempoScale: 1)
        let steps = WaitModeSession.steps(for: phrase)
        #expect(Set(demo.map(\.step)) == Set(0..<steps.count))
        #expect(demo.first?.start == 0)
        // Starts follow the beats at the lesson's tempo.
        let spb = 60 / phrase.tempo
        for d in demo { #expect(abs(d.start - steps[d.step].beat * spb) < 1e-9) }
    }

    /// Feeds audio to the real analyser and checker in wait mode.
    static func listen(_ audio: [Float], expecting lesson: Lesson) -> WaitModeSession {
        let analyzer = SpectralAnalyzer(sampleRate: 48000, config: .default, tuning: Tuning())
        let checker = ExpectationChecker(config: .default)
        var session = WaitModeSession(lesson: lesson)
        checker.expect(session.expected)
        var position = 0
        while position < audio.count && !session.isFinished {
            let n = min(256, audio.count - position)
            let frames = audio.withUnsafeBufferPointer { analyzer.process(UnsafeBufferPointer(rebasing: $0[position..<(position + n)])) }
            position += n
            for frame in frames {
                guard let v = checker.process(checker.detector.process(frame)) else { continue }
                if case .advanced = session.handle(v) { checker.expect(session.expected) }
            }
        }
        return session
    }

    /// The ear hears the teacher's voice as the notes it means to play:
    /// proof the demo is in tune and clear. (In the app the ear is deaf
    /// during demos; this just checks the voice.)
    @Test(arguments: ["01-middle-c", "04-hot-cross-buns", "05-left-hand-hello", "06-ode-to-joy",
                      "09-thirds", "10-c-major-chord", "22-meet-f-sharp", "29-minuet-in-g"])
    func theTeachersVoiceIsInTune(_ id: String) {
        let phrase = Teacher.phrases(of: Self.lesson(id))[0]
        var demo = Teacher.demo(of: phrase)
        for i in demo.indices { demo[i].start += 0.5 }   // let the ear settle first
        let audio = DemoVoice.render(demo)
        #expect(audio.allSatisfy { abs($0) <= 1 })
        #expect((audio.map { abs($0) }.max() ?? 0) > 0.3)
        let session = Self.listen(audio, expecting: phrase)
        #expect(session.isFinished, "\(id): ear stopped at step \(session.current) of \(session.steps.count)")
        #expect(session.wrongAttempts == 0)
    }

    /// A kid copies every phrase of every lesson on the synthetic piano.
    @Test(arguments: ids)
    func kidCopiesEveryPhrase(_ id: String) {
        for (i, phrase) in Teacher.phrases(of: Self.lesson(id)).enumerated() {
            let r = LessonPlaythroughTests.play(phrase, seed: UInt64(i + 3))
            #expect(r.session.isFinished, "\(id) phrase \(i) stuck at \(r.session.current)\n\(r.log.suffix(4).joined(separator: "\n"))")
            #expect(r.session.wrongAttempts == 0, "\(id) phrase \(i): false wrong\n\(r.log.joined(separator: "\n"))")
        }
    }

    /// Ear training: playing the wrong glowing key is noticed, and the right
    /// one is accepted afterwards.
    @Test(arguments: ids)
    func whichNoteHearsRightAndWrong(_ id: String) {
        guard let c = Teacher.challenges(for: Self.lesson(id)).first(where: { $0.kind == .whichNote }),
              let answer = c.answer, let wrong = c.choices.first(where: { $0 != answer }) else { return }
        let notes = [SynthNote(midi: wrong, start: 0.6, velocity: 0.45, release: 1.4),
                     SynthNote(midi: answer, start: 2.0, velocity: 0.4, release: 2.9)]
        let audio = PianoSynth.render(notes: notes, duration: 3.4, seed: 11)
        let session = Self.listen(audio, expecting: c.phrase)
        #expect(session.isFinished, "\(id): \(c.choices) answer \(answer) not heard")
        #expect(session.wrongAttempts == 1, "\(id): wrong key \(Piano.name(wrong)) for \(Piano.name(answer)) not noticed")
    }

    @Test func xpRules() {
        #expect(XP.forChallenge(mistakes: 0, usedHelp: false) == 10)
        #expect(XP.forChallenge(mistakes: 1, usedHelp: false) == 8)
        #expect(XP.forChallenge(mistakes: 9, usedHelp: false) == 4)
        #expect(XP.forChallenge(mistakes: 0, usedHelp: true) == 3)
        #expect(XP.stars(cleanChallenges: 6, of: 7) == 3)
        #expect(XP.stars(cleanChallenges: 5, of: 7) == 2)
        #expect(XP.stars(cleanChallenges: 1, of: 7) == 1)

        // A practice lesson: every challenge is played or answered (no
        // story or explain cards, which always give a flat 3 XP).
        let practice = LessonLibrary.all.first { $0.lessonKind == .practice }!
        var run = TeacherRun(lesson: practice)
        #expect(!run.challenges.contains { $0.kind == .story || $0.kind == .explain })
        let n = run.challenges.count
        run.complete()
        run.noteMistake(); run.complete()
        run.noteHelp(); run.complete()
        while !run.isFinished { run.complete() }
        // After the help, the clean ones build a new combo: +2 from the third.
        let tail = (1...(n - 3)).map { 10 + XP.comboBonus($0) }
        #expect(run.xpEarned == [10, 8, 3] + tail)
        #expect(run.totalXP == 10 + 8 + 3 + tail.reduce(0, +) + XP.lessonBonus)
        #expect(run.bestCombo == n - 3)
        #expect(run.progress == 1)
        var perfect = TeacherRun(lesson: Self.lesson("01-middle-c"))
        while !perfect.isFinished { perfect.complete() }
        let combos = (1...perfect.challenges.count).map { XP.comboBonus($0) }.reduce(0, +)
        #expect(perfect.totalXP == 10 * perfect.challenges.count + combos + XP.lessonBonus + XP.perfectBonus)
        #expect(perfect.combo == perfect.challenges.count)
        #expect(perfect.stars == 3)
    }

    /// From never played to Level 3, and every unit teaches before it
    /// drills, and drills before it plays songs.
    @Test func courseTeachesConceptsBeforeSongs() {
        #expect(Course.stages.map(\.name) == ["First Steps", "Prep A", "Prep B", "Level 1", "Pop Studio", "Level 2", "Level 3"])
        let ids = Course.units.flatMap(\.lessonIDs)
        #expect(ids == LessonLibrary.all.sorted { $0.order < $1.order }.map(\.id))
        #expect(Set(ids).count == LessonLibrary.all.count)
        for u in Course.units {
            let kinds = u.lessonIDs.map { Self.lesson($0).lessonKind }
            #expect(kinds.first == .learn, "\(u.title) starts with \(kinds.first!)")
            #expect(kinds == kinds.sorted(), "\(u.title): \(kinds)")
            #expect(kinds.last == .song, "\(u.title) ends without a song")
            #expect((3...6).contains(u.lessonIDs.count))
        }
        // Every learn and practice lesson names a concept that exists, and
        // a concept is learned before it is practised.
        var learned: Set<String> = []
        for id in ids {
            let l = Self.lesson(id)
            if l.lessonKind == .song { continue }
            let c = try! #require(Concepts.concept(l.concept), "\(id) has no concept")
            if l.lessonKind == .learn { learned.insert(c.id) } else { #expect(learned.contains(c.id), "\(id) drills \(c.id) before it is taught") }
        }
        #expect(learned.count == Concepts.all.count)
    }

    @Test func wardrobeUnlocksInOrder() {
        #expect(Wardrobe.items.map(\.xp) == Wardrobe.items.map(\.xp).sorted())
        #expect(Set(Wardrobe.items.map(\.id)).count == Wardrobe.items.count)
        #expect(Wardrobe.unlocked(atXP: 0).isEmpty)
        #expect(Wardrobe.newlyUnlocked(from: 100, to: 230).map(\.id) == ["headphones", "sunglasses"])
        #expect(Wardrobe.next(afterXP: 120)?.id == "sunglasses")
        // A first lesson (about 70 XP) earns the first item.
        #expect(Wardrobe.items[0].xp <= 70)
        var outfit = PipOutfit()
        outfit.toggle(Wardrobe.item("crown")!)
        outfit.toggle(Wardrobe.item("bowtie")!)
        #expect(outfit == PipOutfit(head: "crown", neck: "bowtie"))
        outfit.toggle(Wardrobe.item("crown")!)
        #expect(outfit.head == nil)
        outfit.toggle(Wardrobe.item("wizard")!)
        #expect(outfit.keepingOnly(unlockedAt: 100) == PipOutfit(neck: "bowtie"))
    }

    @Test func chestsOpenWhenAUnitIsDone() {
        let unit1 = Course.units[0].lessonIDs
        var stars = Dictionary(uniqueKeysWithValues: unit1.map { ($0, 1) })
        #expect(Treasure.chestsToOpen(starsByLesson: stars, opened: []) == [1])
        #expect(Treasure.chestsToOpen(starsByLesson: stars, opened: [Treasure.chestID(unit: 1)]).isEmpty)
        stars[unit1[2]] = 0
        #expect(Treasure.completedUnits(starsByLesson: stars).isEmpty)
    }

    @Test func lessonsFollowTheTeachingOrder() {
        let run = Teacher.challenges(for: Self.lesson("06-ode-to-joy"))
        let kinds = run.map(\.kind)
        // Pulse and ears before notation; performance last.
        #expect(kinds.firstIndex(of: .rhythmEcho)! < kinds.firstIndex(of: .listenAndCopy)!)
        #expect(kinds.firstIndex(of: .copyByEar)! < kinds.firstIndex(of: .listenAndCopy)!)
        #expect(kinds.last == .readAndPlay)
        // A duet with Pip in every other song (even-numbered lessons).
        #expect(kinds.contains(.improvise) == Self.lesson("06-ode-to-joy").order.isMultiple(of: 2))
        let duets = LessonLibrary.all.filter { $0.lessonKind == .song }
            .filter { Teacher.challenges(for: $0).contains { $0.kind == .improvise } }
        #expect(duets.count >= 10, "only \(duets.count) songs have a duet")
        // The warm-up reviews the lesson before.
        let previous = Set(Teacher.singleNotes(in: Teacher.previousLesson(before: Self.lesson("06-ode-to-joy"))!))
        let warm = WaitModeSession.steps(for: run[0].phrase)[0].notes
        #expect(warm.isSubset(of: previous))
    }

    @Test(arguments: ids)
    func rhythmsAreSensible(_ id: String) {
        guard let (beats, key) = Teacher.rhythm(of: Self.lesson(id)) else { return }
        #expect(beats.first == 0 && beats.count >= 3 && beats.count <= 6)
        #expect(zip(beats, beats.dropFirst()).allSatisfy { $0 < $1 })
        #expect(Teacher.singleNotes(in: Self.lesson(id)).contains(key))
    }

    @Test func rhythmJudgeListensLikeATeacher() {
        let pattern = [0.0, 1, 2, 2.5, 3]
        let spb = 0.6
        let exact = pattern.map { 10 + $0 * spb }
        #expect(RhythmJudge.judge(taps: exact, pattern: pattern, secondsPerBeat: spb).grade == .great)
        // Steady but 25% slower: still great.
        let slower = pattern.map { 3 + $0 * spb * 1.25 }
        let r = RhythmJudge.judge(taps: slower, pattern: pattern, secondsPerBeat: spb)
        #expect(r.grade == .great)
        #expect(abs(r.stretch - 1.25) < 0.01)
        // Evenly spaced taps are a different rhythm.
        let even = (0..<5).map { Double($0) * 0.75 * spb }
        #expect(RhythmJudge.judge(taps: even, pattern: pattern, secondsPerBeat: spb).grade == .tryAgain)
        // Wrong number of taps.
        #expect(RhythmJudge.judge(taps: Array(exact.prefix(3)), pattern: pattern, secondsPerBeat: spb).grade == .tryAgain)
        // Small human wobble is fine.
        var wobbly = exact
        wobbly[2] += 0.08; wobbly[3] -= 0.06
        #expect(RhythmJudge.judge(taps: wobbly, pattern: pattern, secondsPerBeat: spb).grade == .great)
    }

    /// End to end: a synthetic kid taps the rhythm on the synthetic piano;
    /// the real ear's onsets feed the judge.
    @Test(arguments: ["04-hot-cross-buns", "06-ode-to-joy", "07-waltz-in-three", "17-mary-had-a-little-lamb"])
    func rhythmEchoThroughTheEar(_ id: String) {
        let lesson = Self.lesson(id)
        let (beats, key) = Teacher.rhythm(of: lesson)!
        let spb = 60 / (min(lesson.tempo, 100) * 0.85)
        let kidSpb = spb * 1.1                      // a bit slower than Pip
        let notes = beats.map { SynthNote(midi: key, start: 0.6 + $0 * kidSpb, velocity: 0.4, release: 0.6 + $0 * kidSpb + 0.2) }
        let audio = PianoSynth.render(notes: notes, duration: 0.6 + (beats.last ?? 0) * kidSpb + 1, seed: 5)
        let analyzer = SpectralAnalyzer(sampleRate: 48000, config: .default, tuning: Tuning())
        let checker = ExpectationChecker(config: .default)
        checker.expect([key])
        var taps: [Double] = []
        var position = 0
        while position < audio.count {
            let n = min(256, audio.count - position)
            let frames = audio.withUnsafeBufferPointer { analyzer.process(UnsafeBufferPointer(rebasing: $0[position..<(position + n)])) }
            position += n
            for frame in frames {
                guard let v = checker.process(checker.detector.process(frame)), v.isCorrect else { continue }
                taps.append(v.onsetTime)
                checker.expect([key])
            }
        }
        let r = RhythmJudge.judge(taps: taps, pattern: beats, secondsPerBeat: spb)
        #expect(taps.count == beats.count, "\(id): heard \(taps.count) of \(beats.count) taps")
        #expect(r.grade == .great, "\(id): \(r)")
    }

    @Test func improvisationNeedsAFewNotesAndAHomecoming() {
        #expect(!ImprovJudge.isComplete([60, 62, 64], home: 60))
        #expect(!ImprovJudge.isComplete([60, 62, 64, 65], home: 60))
        #expect(ImprovJudge.isComplete([64, 62, 65, 67, 60], home: 60))
        #expect(ImprovJudge.isComplete([64, 62, 65, 72], home: 60))   // any C
        let (q, allowed, home) = Teacher.improvisation(for: Self.lesson("06-ode-to-joy"))!
        #expect(allowed.contains(home))
        #expect(WaitModeSession.steps(for: q).count >= 3)
        #expect(q.problems().isEmpty, "\(q.problems())")
    }

    @Test func spotPracticeZoomsIn() {
        let lesson = Self.lesson("06-ode-to-joy")
        let steps = WaitModeSession.steps(for: lesson)
        for i in [0, 3, 4, steps.count - 1] {
            let spot = try! #require(Teacher.spot(in: lesson, aroundStep: i))
            let spotSteps = WaitModeSession.steps(for: spot).count
            #expect((2...12).contains(spotSteps))
            #expect(spotSteps < steps.count)
        }
        var trouble = TroubleSpots()
        trouble.miss(at: 3); trouble.miss(at: 5); trouble.miss(at: 3)
        #expect(trouble.worst() == 3)
        #expect(TroubleSpots().worst() == nil)

        var run = TeacherRun(lesson: lesson)
        let n = run.challenges.count
        run.complete()
        run.insertNext(Challenge(id: 0, kind: .spotPractice, phrase: Teacher.spot(in: lesson, aroundStep: 3)!,
                                 choices: [], answer: nil, repeats: 3, prompt: "spot"))
        #expect(run.current?.kind == .spotPractice)
        #expect(run.challenges.count == n + 1)
        #expect(Set(run.challenges.map(\.id)).count == n + 1)
    }

    /// Joined phrases and spot drills are playable through the ear too.
    @Test(arguments: ids)
    func kidPlaysJoinedPhrases(_ id: String) {
        for c in Teacher.challenges(for: Self.lesson(id)) where c.kind == .putTogether {
            // Same seed as the whole-lesson playthrough. Lesson 12 (melody an octave over a
            // held left-hand note) is a known weak spot on some seeds: see README.
            let r = LessonPlaythroughTests.play(c.phrase)
            #expect(r.session.isFinished && r.session.wrongAttempts == 0, "\(id)\n\(r.log.suffix(5).joined(separator: "\n"))")
        }
    }
}

/// The very first lesson starts from zero: sitting, any key, low and high,
/// black keys, with nothing to read.
@Test func firstLessonStartsFromZero() throws {
    let lesson = try #require(LessonLibrary.all.first { $0.id == "learn-hello-piano" })
    #expect(Course.units.first?.lessonIDs.first == "learn-hello-piano")
    let run = Teacher.challenges(for: lesson)
    let anyKeys = run.filter { $0.kind == .playAny }
    #expect(anyKeys.count >= 3)
    #expect(anyKeys.first?.choices.isEmpty == true, "first: any key at all")
    let hinted = anyKeys.allSatisfy { $0.hint != nil }
    #expect(hinted)
    let reading = run.contains { $0.kind == .readAndPlay || $0.kind == .findNote || $0.kind == .nameNote }
    #expect(!reading)
    // No playing before the first explanation.
    let opensWithIdeas = run.prefix(3).allSatisfy { $0.kind == .explain }
    #expect(opensWithIdeas)
}
