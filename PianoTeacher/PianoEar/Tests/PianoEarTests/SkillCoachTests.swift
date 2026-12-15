import Foundation
import Testing
@testable import PianoLessons

/// Pattern Coach: sorting slips into skills, learning each kid's weak spots,
/// and building drills for them.
struct SkillCoachTests {
    let now = Date(timeIntervalSince1970: 1_765_800_000)

    func attempt(_ expected: [Int], heard: [Int] = [], hands: [String] = ["right"], key: Int = 0,
                 previous: [Int] = [], timing: Double? = nil, missed: Bool = false,
                 daysAgo: Double = 0) -> SkillAttempt {
        SkillAttempt(date: now.addingTimeInterval(-daysAgo * 86_400), lessonID: "t", expected: expected,
                     heard: heard, hands: hands, keySignature: key, previous: previous,
                     timing: timing, missed: missed)
    }

    @Test func forgettingTheKeySignatureIsBlamedOnTheKey() {
        // G major: F♯ expected (66), F natural heard (65).
        let a = attempt([66], heard: [65], key: 1, previous: [67])
        #expect(SkillCoach.blame(a).contains(.keySignature))
        #expect(!SkillCoach.blame(a).contains(.handPosition))
    }

    @Test func neighbourSlipIsHandPosition() {
        let a = attempt([64], heard: [65], previous: [62])
        #expect(SkillCoach.blame(a).contains(.handPosition))
    }

    @Test func octaveSlipIsAReadingProblem() {
        let a = attempt([72], heard: [60], previous: [71])
        let b = SkillCoach.blame(a)
        #expect(!b.isDisjoint(with: [.noteReading, .ledgerLines, .bassClef]))
        #expect(!b.contains(.handPosition))
    }

    @Test func rushingIsASteadyBeatProblem() {
        let a = attempt([60], previous: [62], timing: -0.3)
        #expect(SkillCoach.blame(a).contains(.steadyBeat))
        #expect(!a.isClean)
    }

    @Test func cleanPlaysAreNotBlamed() {
        let a = attempt([60], previous: [62])
        #expect(a.isClean)
        #expect(SkillCoach.blame(a).isEmpty)
    }

    @Test func aKidWhoForgetsFSharpGetsKeySignatureFocus() {
        var log: [SkillAttempt] = []
        for day in 0..<6 {
            // Lots of clean C-major steps.
            for n in [60, 62, 64, 65, 67] { log.append(attempt([n], previous: [n - 2], daysAgo: Double(day))) }
            // F♯ in G major goes wrong most times.
            log.append(attempt([66], heard: day % 3 == 0 ? [] : [65], key: 1, previous: [67], daysAgo: Double(day)))
            log.append(attempt([67], key: 1, previous: [66], daysAgo: Double(day)))
        }
        let focus = SkillCoach.focus(log, now: now)
        #expect(focus.first?.skill == .keySignature, "\(focus.map(\.skill))")
        #expect(SkillCoach.usualKey(for: .keySignature, in: log) == 1)
        let state = SkillCoach.model(log, now: now)
        #expect((state[.handPosition]?.mastery ?? 0) > (state[.keySignature]?.mastery ?? 1))
    }

    @Test func oldSlipsFadeOutOfFocus() {
        var log: [SkillAttempt] = []
        for _ in 0..<4 { log.append(attempt([66], heard: [65], key: 1, previous: [67], daysAgo: 40)) }
        #expect(SkillCoach.focus(log, now: now).isEmpty)
    }

    @Test func oneSlipIsNotAPattern() {
        let log = [attempt([66], heard: [65], key: 1, previous: [67])]
        #expect(SkillCoach.focus(log, now: now).isEmpty)
    }

    @Test func everyDrillIsAValidLesson() {
        for skill in Skill.allCases {
            for key in [-3, -1, 0, 1, 2] {
                let id = SkillCoach.id(skill, key: key, day: "2026-12-15")
                guard let lesson = SkillCoach.lesson(id: id) else {
                    Issue.record("no drill for \(id)"); continue
                }
                #expect(lesson.id == id)
                #expect(lesson.problems().isEmpty, "\(id): \(lesson.problems())")
                #expect(lesson.events.count >= 6, "\(id)")
                #expect(LessonLibrary.lesson(id)?.id == id)
            }
        }
    }

    @Test func keySignatureDrillsStayInTheirKey() {
        let lesson = SkillCoach.lesson(id: SkillCoach.id(.keySignature, key: -2, day: "2026-12-15"))!
        #expect(lesson.keySignature == -2)
        // B♭ major: no B natural or E natural anywhere.
        let pcs = Set(lesson.events.flatMap(\.notes).map { $0 % 12 })
        #expect(!pcs.contains(11) && !pcs.contains(4))
        #expect(pcs.contains(10) || pcs.contains(3))
    }

    @Test func drillsChangeFromDayToDay() {
        let a = SkillCoach.lesson(id: SkillCoach.id(.leaps, day: "2026-12-15"))!
        let b = SkillCoach.lesson(id: SkillCoach.id(.leaps, day: "2026-12-16"))!
        #expect(a.events.map(\.notes) != b.events.map(\.notes))
    }

    @Test func garbageIDsReturnNil() {
        #expect(SkillCoach.lesson(id: "coach-") == nil)
        #expect(SkillCoach.lesson(id: "coach-nope-10-x") == nil)
        #expect(SkillCoach.lesson(id: "coach-leaps-abc-x") == nil)
    }

    /// End to end: a synthetic kid who plays F instead of F♯ through the real
    /// ear, and the coach blames the key signature.
    @Test func earVerdictsFeedTheCoach() {
        let lesson = SkillCoach.lesson(id: SkillCoach.id(.keySignature, key: 1, day: "2026-12-15"))!
        let steps = WaitModeSession.steps(for: lesson)
        guard let i = steps.firstIndex(where: { $0.notes == [66] }) else {
            Issue.record("no F♯ in the G-major drill"); return
        }
        let run = LessonPlaythroughTests.play(lesson, mistakes: [i: 65])
        #expect(run.session.isFinished)
        #expect(run.log.contains { $0.contains("tryAgain") && $0.contains("F") }, "the ear should hear the F: \(run.log)")
        let a = SkillAttempt.step(i, of: lesson, steps: steps, heard: [65], date: now)!
        #expect(SkillCoach.blame(a).contains(.keySignature))
    }

    @Test func runsTurnIntoAttempts() {
        let lesson = LessonLibrary.all.first { $0.kind == .song }!
        let steps = WaitModeSession.steps(for: lesson)
        let all = SkillCoach.attempts(lesson, slips: [2: [61]], date: now)
        #expect(all.count == steps.count)
        #expect(!all[2].isClean && all[0].isClean)
        #expect(SkillCoach.attempts(lesson, slips: [:], upTo: 3).count == 3)
    }

    @Test func reportListsPatterns() {
        var log: [SkillAttempt] = []
        for d in 0..<5 { log.append(attempt([66], heard: [65], key: 1, previous: [67], daysAgo: Double(d))) }
        let r = TeacherReport.build(name: "Sam", records: [], practice: [], skills: log, now: now)
        #expect(r.patterns.first?.hasPrefix("Key signatures") == true)
        #expect(r.text.contains("Patterns I've noticed"))
    }
}
