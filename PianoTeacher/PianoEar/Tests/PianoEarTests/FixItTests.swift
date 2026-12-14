import Foundation
import Testing
@testable import PianoEar
@testable import PianoLessons

/// Fix-it Missions: trouble spots remembered across lessons, squashed by
/// three perfect runs in a row.
struct FixItTests {
    static let cal = StudioTests.cal
    static func day(_ n: Int, hour: Int = 17) -> Date { StudioTests.day(n, hour: hour) }
    static let piece = LessonLibrary.all.first { $0.lessonKind == .song && $0.barCount >= 8 }!

    @Test func slipsMapToThePieceFromSectionsPhrasesAndWholePieces() {
        let bpb = Self.piece.beatsPerBar
        #expect(FixIt.locate(Self.piece, beat: bpb * 5 + 1) == FixIt.Spot(lessonID: Self.piece.id, bar: 5))
        // A teacher phrase starting at bar 4.
        let phrase = Teacher.phrases(of: Self.piece).first { Teacher.beatOffset(of: $0) > 0 }!
        let offsetBar = Int(Teacher.beatOffset(of: phrase) / bpb)
        #expect(FixIt.locate(phrase, beat: bpb + 0.5) == FixIt.Spot(lessonID: Self.piece.id, bar: offsetBar + 1))
        // A recital section.
        let s = Recital.sections(of: Self.piece)[1]
        let section = LessonLibrary.lesson(Recital.sectionID(Self.piece.id, s, hand: .both))!
        #expect(FixIt.locate(section, beat: 0) == FixIt.Spot(lessonID: Self.piece.id, bar: s.startBar))
        // Not pieces: drills, sight reading, missions.
        #expect(FixIt.locate(Technique.drills(for: .prepA)[0], beat: 0) == nil)
        #expect(FixIt.locate(SightReading.lesson(id: SightReading.id(.prepA, day: "20270104"))!, beat: 0) == nil)
        let spots = [FixIt.Spot(lessonID: "a-b", bar: 3), FixIt.Spot(lessonID: "my-x1", bar: 0)]
        #expect(FixIt.decode(FixIt.encode(spots)) == spots)
    }

    @Test func aSpotBecomesABugAfterRepeatedSlipsAndIsSquashedByAMission() {
        let spot = FixIt.Spot(lessonID: Self.piece.id, bar: 5)
        let other = FixIt.Spot(lessonID: Self.piece.id, bar: 2)
        var records = [PlayRecord(lessonID: Self.piece.id, date: Self.day(0), stars: 2, slips: [spot, other])]
        // One slip each: not bugs yet.
        #expect(FixIt.board(records, now: Self.day(0), calendar: Self.cal).open.isEmpty)
        // A second day slipping on bar 6: a bug.
        records.append(PlayRecord(lessonID: Self.piece.id, date: Self.day(1), stars: 2, mode: "play", slips: [spot]))
        var board = FixIt.board(records, now: Self.day(1), calendar: Self.cal)
        #expect(board.open.map(\.spot) == [spot])
        #expect(board.open[0].days == 2 && board.open[0].slips == 2)

        // It's in the Studio's plan the next day, and the mission is playable.
        let hw = Studio.homework(records: records, week: 0, weekStart: Self.day(0, hour: 0), calendar: Self.cal)
        let plan = Studio.dailyPlan(records: records, homework: hw, favouriteSong: nil, now: Self.day(2), calendar: Self.cal)
        let item = plan.first { $0.kind == .fixIt }
        #expect(item != nil)
        let id = FixIt.missionID(spot)
        #expect(item?.action == .fixIt(id))
        let mission = LessonLibrary.lesson(id)!
        #expect(mission.problems().isEmpty, "\(mission.problems())")
        #expect(WaitModeSession.steps(for: mission).count >= 3)
        #expect(mission.title.contains("bar 6"))

        // Squash it.
        records.append(PlayRecord(lessonID: id, date: Self.day(2), stars: 3, xp: FixIt.xp, mode: "fixit"))
        board = FixIt.board(records, now: Self.day(2), calendar: Self.cal)
        #expect(board.open.isEmpty)
        #expect(board.squashed.map(\.spot) == [spot])
        // Ticked off in today's plan, and it stays there.
        let after = Studio.dailyPlan(records: records, homework: hw, favouriteSong: nil, now: Self.day(2, hour: 19), calendar: Self.cal)
        #expect(after.first { $0.kind == .fixIt }?.done == true)

        // Old slips don't bring it back; new ones can.
        records.append(PlayRecord(lessonID: Self.piece.id, date: Self.day(3), stars: 3, slips: [spot]))
        #expect(FixIt.board(records, now: Self.day(3), calendar: Self.cal).open.isEmpty)
        records.append(PlayRecord(lessonID: Self.piece.id, date: Self.day(3, hour: 18), stars: 3, slips: [spot, spot]))
        #expect(FixIt.board(records, now: Self.day(3), calendar: Self.cal).open.map(\.spot) == [spot])
    }

    @Test func oldSlipsFadeAndTheWorstBugComesFirst() {
        let a = FixIt.Spot(lessonID: Self.piece.id, bar: 1), b = FixIt.Spot(lessonID: Self.piece.id, bar: 3)
        let records = [
            PlayRecord(lessonID: Self.piece.id, date: Self.day(0), slips: [a, a, a]),
            PlayRecord(lessonID: Self.piece.id, date: Self.day(20), slips: [b, b, b]),
        ]
        #expect(FixIt.board(records, now: Self.day(21), calendar: Self.cal).open.map(\.spot) == [b, a])
        #expect(FixIt.board(records, now: Self.day(30), calendar: Self.cal).open.map(\.spot) == [b])
    }

    /// Every bar of every song makes a valid mission, and the synthetic kid
    /// finishes nearly all of them. (A few bars out of context hit the ear's
    /// known weak spot: a melody note an octave above a held bass note.)
    @Test func everySongBarMakesAPlayableMission() {
        var total = 0
        var stuck: [String] = []
        for lesson in LessonLibrary.all where lesson.lessonKind == .song {
            for bar in 0..<lesson.barCount {
                let id = FixIt.missionID(FixIt.Spot(lessonID: lesson.id, bar: bar))
                guard let m = FixIt.missionLesson(id) else { continue }   // a bar of rests
                #expect(m.problems().isEmpty, "\(id): \(m.problems())")
                total += 1
                let r = LessonPlaythroughTests.play(m)
                if !r.session.isFinished { stuck.append(id) }
                #expect(r.session.wrongAttempts == 0, "\(id): false wrong flag")
            }
        }
        #expect(total > 300)
        #expect(Double(stuck.count) / Double(total) < 0.02, "\(stuck.count) of \(total) stuck: \(stuck)")
    }
}
