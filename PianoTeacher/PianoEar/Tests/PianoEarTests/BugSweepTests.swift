import Foundation
import Testing
@testable import PianoLessons

/// Regression tests for the December bug sweep.
struct BugSweepTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto")!
        return c
    }

    @Test func streakBadgesUseTheLongestRunEver() {
        let cal = calendar
        let today = cal.startOfDay(for: Date(timeIntervalSince1970: 1_765_800_000))
        var byDay: [Date: Double] = [:]
        // Seven days in a row, ending ten days ago, then nothing.
        for back in 10..<17 { byDay[cal.date(byAdding: .day, value: -back, to: today)!] = 600 }
        #expect(PracticeStats.streak(byDay, today: today, calendar: cal) == 0)
        #expect(PracticeStats.longestStreak(byDay, calendar: cal) == 7)
    }

    @Test func onlyRealLessonsCountAsLessons() {
        let d = Date()
        #expect(PlayRecord(lessonID: "a", date: d, mode: nil).isLesson)
        #expect(PlayRecord(lessonID: "a", date: d, mode: "teach").isLesson)
        for mode in ["breathe", "theory", "exam", "chest", "quest", "dynamics", "take"] {
            #expect(!PlayRecord(lessonID: "a", date: d, mode: mode).isLesson, "\(mode)")
        }
        #expect(PlayRecord(lessonID: "a", date: d, mode: "dynamics").isPlaying)
        #expect(!PlayRecord(lessonID: "a", date: d, mode: "breathe").isPlaying)
    }

    @Test func chestIDsDoNotDependOnUnitPosition() {
        let units = Course.units
        guard let unit = units.dropFirst(5).first else { return }
        #expect(Treasure.chestID(unit: unit.id) == "chest-\(unit.lessonIDs[0])")
    }

    @Test func sharpsDoNotCarryAcrossStaves() {
        let lesson = Lesson(id: "acc", title: "Acc", summary: "", order: 0, tempo: 80, timeSignature: [4, 4],
                            keySignature: 0, hands: .both,
                            events: [LessonEvent(beat: 0, duration: 1, notes: [61], hand: .right),
                                     LessonEvent(beat: 1, duration: 1, notes: [49], hand: .left),
                                     LessonEvent(beat: 2, duration: 1, notes: [61], hand: .left),
                                     LessonEvent(beat: 3, duration: 1, notes: [], hand: .right)],
                            kind: .practice, concept: nil)
        let layout = ScoreLayout(lesson: lesson)
        // C#4 in the right hand, then C#4 in the left hand: both need a sharp.
        let sharps = layout.heads.filter { $0.midi == 61 && $0.accidental == .sharp }
        #expect(sharps.count == 2)
    }

    @Test func sixFlatKeySpellsCFlat() {
        let s = ScoreLayout.spell(71, preferFlats: true, key: -6)
        #expect(s.letter == 0 && s.alter == -1 && s.octave == 5)   // C♭5, sounds as B4
        let e = ScoreLayout.spell(65, preferFlats: false, key: 6)
        #expect(e.letter == 2 && e.alter == 1 && e.octave == 4)    // E♯4, sounds as F4
    }

    @Test func zeroBeatTimeSignatureFallsBack() {
        let lesson = Lesson(id: "z", title: "Z", summary: "", order: 0, tempo: 80, timeSignature: [0, 4],
                            keySignature: 0, hands: .right,
                            events: [LessonEvent(beat: 0, duration: 1, notes: [60], hand: .right)],
                            kind: .practice, concept: nil)
        #expect(lesson.beatsPerBar == 4)
    }

    @Test func emptyClaudeAnswerIsRejected() throws {
        let inner = #"{"title":"","timeSignature":[4,4],"keySignature":0,"measures":[]}"#
        let body: [String: Any] = ["stop_reason": "end_turn", "content": [["type": "text", "text": inner]]]
        let data = try JSONSerialization.data(withJSONObject: body)
        #expect(throws: (any Error).self) { try ClaudeSheetReader.score(from: data, status: 200) }
    }

    @Test func oddClaudeMeterKeepsBarsAndMeterInStep() {
        var score = SheetScore(title: "x", tempo: 90, timeSignature: [9, 16], keySignature: 0, measures: [])
        #expect(score.safeTimeSignature == [4, 4])
        #expect(score.barBeats == 4)
        score.timeSignature = [3, 4]
        #expect(score.barBeats == 3)
    }

    @Test func sixNineAndHalfDiminishedChordsParse() {
        #expect(ChordSymbol.parse("C6/9")?.bass == nil)
        #expect(ChordSymbol.parse("C6/9") != nil)
        #expect(ChordSymbol.parse("Bø7")?.quality == .diminished)
    }

    @Test func restFillUsesDrawableLengths() {
        let rests = Teacher.restFill(from: 2, to: 4.5, hand: .right)
        #expect(rests.map(\.duration) == [2, 0.5])
        #expect(rests.allSatisfy { Lesson.drawableDurations.contains($0.duration) })
    }

    @Test func timewiseMusicXMLIsRejectedClearly() {
        let xml = #"<?xml version="1.0"?><score-timewise><measure number="1"><part id="P1"><note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration></note></part></measure></score-timewise>"#
        #expect(throws: MusicXMLImport.Failure.self) {
            try MusicXMLImport.lesson(from: Data(xml.utf8), id: "t", fallbackTitle: "t")
        }
    }
}

struct CarolsTests {
    @Test func everyCarolIsARealLesson() {
        for c in Carols.all {
            let lesson = LessonLibrary.lesson(c.lessonID)
            #expect(lesson != nil, "\(c.lessonID)")
            #expect(lesson?.problems().isEmpty == true, "\(c.lessonID): \(lesson?.problems() ?? [])")
        }
        #expect(Set(Carols.all.map(\.id)).count == Carols.all.count)
    }

    @Test func theSeasonRunsThroughDecemberToTwelfthNight() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func d(_ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: day))! }
        #expect(Carols.inSeason(d(12, 1), calendar: cal))
        #expect(Carols.inSeason(d(1, 6), calendar: cal))
        #expect(!Carols.inSeason(d(1, 7), calendar: cal))
        #expect(!Carols.inSeason(d(11, 30), calendar: cal))
    }

    @Test func nextCarolIsTheEasiestUnfinished() {
        #expect(Carols.next(finished: [])?.lessonID == "song-jingle-bells-easy")
        #expect(Carols.next(finished: ["song-jingle-bells-easy"])?.lessonID == "song-we-wish-you")
    }
}
