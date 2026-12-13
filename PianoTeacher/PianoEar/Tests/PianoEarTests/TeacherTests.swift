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
        #expect((5...7).contains(run.count), "\(id): \(run.count) challenges")
        #expect(run.first?.kind == .findNote)
        #expect(run.last?.kind == .readAndPlay)
        #expect(run.map(\.id) == Array(0..<run.count))
        // Never two of the same kind in a row: it should feel varied.
        for (a, b) in zip(run, run.dropFirst()) { #expect(a.kind != b.kind, "\(id): two \(a.kind) in a row") }
        for c in run {
            #expect(!WaitModeSession.steps(for: c.phrase).isEmpty, "\(id): challenge \(c.id) has nothing to play")
            switch c.kind {
            case .nameNote:
                let answer = try! #require(c.answer)
                #expect(c.choices.count == 3 && c.choices.contains(answer))
                #expect(Set(c.choices.map { Teacher.letter($0) }).count == 3, "\(id): repeated note names \(c.choices)")
            case .whichNote:
                let answer = try! #require(c.answer)
                #expect(c.choices.contains(answer) && (2...3).contains(c.choices.count))
                for a in c.choices { for b in c.choices where a < b {
                    #expect(b - a >= 2 && ![12, 19, 24].contains(b - a), "\(id): choices \(c.choices) are too alike")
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

        var run = TeacherRun(lesson: Self.lesson("04-hot-cross-buns"))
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

    @Test func courseHasSixUnitsOfFive() {
        #expect(Course.units.count == 6)
        #expect(Course.units.allSatisfy { $0.lessonIDs.count == 5 })
        #expect(Course.units.flatMap(\.lessonIDs) == LessonLibrary.all.sorted { $0.order < $1.order }.map(\.id))
        #expect(Course.unit(containing: "12-ode-to-joy-together")?.id == 3)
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
}
