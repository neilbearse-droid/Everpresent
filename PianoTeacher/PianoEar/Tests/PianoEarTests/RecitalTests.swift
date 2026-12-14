import Foundation
import Testing
@testable import PianoEar
@testable import PianoLessons

/// Recital Prep and importing a teacher's sheet music.
struct RecitalTests {
    static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto")!
        return c
    }()
    static func day(_ n: Int, hour: Int = 17) -> Date {
        let start = cal.date(from: DateComponents(year: 2027, month: 3, day: 1, hour: hour))!
        return cal.date(byAdding: .day, value: n, to: start)!
    }
    /// A two-handed song from the course.
    static let piece: Lesson = LessonLibrary.all.first { $0.lessonKind == .song && $0.hands == .both && $0.barCount >= 8 }!
    static func plan(days: Int) -> RecitalPlan {
        RecitalPlan(pieceID: piece.id, event: "Spring recital", date: day(days, hour: 9), started: day(0, hour: 9))
    }

    // MARK: Sections

    @Test func sectionsCoverThePieceAndAreValid() {
        for lesson in LessonLibrary.all where lesson.lessonKind == .song {
            let secs = Recital.sections(of: lesson)
            #expect(!secs.isEmpty, "\(lesson.id)")
            #expect(secs.first?.startBar == 0)
            #expect(secs.last?.endBar == max(1, lesson.barCount), "\(lesson.id)")
            for (a, b) in zip(secs, secs.dropFirst()) { #expect(a.endBar == b.startBar) }
            for s in secs {
                let hands: [Hand] = lesson.hands == .both ? [.both, .right, .left] : [lesson.hands]
                for h in hands {
                    let id = Recital.sectionID(lesson.id, s, hand: h)
                    guard let l = LessonLibrary.lesson(id) else {
                        // Only a one-hand slice may be silent.
                        #expect(h != .both, "\(id)")
                        continue
                    }
                    #expect(l.id == id)
                    #expect(l.problems().isEmpty, "\(id): \(l.problems())")
                    #expect(!WaitModeSession.steps(for: l).isEmpty, "\(id)")
                }
            }
        }
    }

    // MARK: The plan

    @Test func aNewPlanStartsWithLearningSectionsHandsSeparately() {
        let p = Self.plan(days: 21)
        let tasks = Recital.today(p, records: [], now: Self.day(0), calendar: Self.cal)
        #expect(!tasks.isEmpty)
        #expect(tasks.allSatisfy { !$0.done })
        #expect(tasks.first?.title.contains("right hand") == true)
        #expect(tasks.contains { $0.title.contains("hands together") })
        #expect(!tasks.contains { $0.title == "Mock recital" })
        let prog = Recital.progress(p, records: [], calendar: Self.cal)!
        #expect(prog.phase == .learn)
        #expect(prog.fraction == 0)
        #expect(Recital.daysLeft(p, now: Self.day(0), calendar: Self.cal) == 21)
    }

    /// A kid who does each day's tasks well reaches "ready" before the date.
    @Test func doingTheDailyPlanGetsYouReady() {
        let p = Self.plan(days: 21)
        var records: [PlayRecord] = []
        var phases: [Recital.Phase] = []
        for d in 0..<21 {
            let now = Self.day(d)
            let tasks = Recital.today(p, records: records, now: now, calendar: Self.cal)
            for t in tasks where !t.done {
                switch t.action {
                case .learn(let id): records.append(PlayRecord(lessonID: id, date: now, stars: 3))
                case .play(let id, let tempo):
                    records.append(PlayRecord(lessonID: id, date: now, stars: 3, mode: "play", tempoPercent: tempo))
                case .perform(let id, let tempo):
                    records.append(PlayRecord(lessonID: id, date: now, stars: 3, mode: "recital", tempoPercent: tempo))
                case .breathe: records.append(PlayRecord(lessonID: "breathe", date: now))
                default: break
                }
            }
            // Ticked off once done.
            #expect(Recital.today(p, records: records, now: now, calendar: Self.cal).allSatisfy { $0.done }, "day \(d)")
            phases.append(Recital.progress(p, records: records, calendar: Self.cal)!.phase)
        }
        let prog = Recital.progress(p, records: records, calendar: Self.cal)!
        #expect(prog.ready, "\(prog)")
        #expect(prog.fraction == 1)
        #expect(phases == phases.sorted(), "phases only move forward")
        #expect(Recital.milestones(p, progress: prog, calendar: Self.cal).allSatisfy { $0.met })
    }

    @Test func lastDaysTaperAndShowDayIsGentle() {
        let p = Self.plan(days: 10)
        let before = Recital.today(p, records: [], now: Self.day(9), calendar: Self.cal)
        #expect(before.count == 2)
        #expect(before.contains { if case .breathe = $0.action { true } else { false } })
        let show = Recital.today(p, records: [], now: Self.day(10), calendar: Self.cal)
        #expect(show.first.map { if case .breathe = $0.action { true } else { false } } == true)
        #expect(Recital.today(p, records: [], now: Self.day(11), calendar: Self.cal).isEmpty)
        #expect(Recital.targetPhase(p, now: Self.day(10), calendar: Self.cal) == .showDay)
        #expect(Recital.targetPhase(p, now: Self.day(12), calendar: Self.cal) == .done)
    }

    @Test func behindScheduleStillRehearsesPerformingNearTheEnd() {
        let p = Self.plan(days: 14)
        // Day 11 of 14, nothing done: still learning, but a mock recital is in.
        let tasks = Recital.today(p, records: [], now: Self.day(11), calendar: Self.cal)
        #expect(tasks.contains { $0.title == "Mock recital" })
        let prog = Recital.progress(p, records: [], calendar: Self.cal)!
        let talk = Recital.pepTalk(p, progress: prog, now: Self.day(11), calendar: Self.cal)
        #expect(talk.contains("behind") || talk.contains("catch up") || talk.contains("today"), "\(talk)")
        #expect(Recital.targetPhase(p, now: Self.day(11), calendar: Self.cal) == .perform)
    }

    @Test func pepTalksForTheBigDay() {
        let p = Self.plan(days: 5)
        let prog = Recital.progress(p, records: [], calendar: Self.cal)!
        let showDay = Recital.pepTalk(p, progress: prog, now: Self.day(5), calendar: Self.cal)
        #expect(!showDay.isEmpty)
        let after = Recital.pepTalk(p, progress: prog, now: Self.day(6), calendar: Self.cal)
        #expect(after.contains("did it"))
        for r in Recital.Reflection.allCases { #expect(!r.reply.isEmpty) }
    }

    @Test func trickySectionIsTheWeakestOne() {
        let p = Self.plan(days: 21)
        let secs = Recital.sections(of: Self.piece)
        #expect(secs.count >= 2)
        var records = secs.flatMap { s in
            [Hand.both, .right, .left].map { PlayRecord(lessonID: Recital.sectionID(Self.piece.id, s, hand: $0), date: Self.day(0), stars: 3) }
        }
        for s in secs {
            let stars = s.index == 1 ? 1 : 3
            records.append(PlayRecord(lessonID: Recital.sectionID(Self.piece.id, s, hand: .both), date: Self.day(1),
                                      stars: stars, mode: "play", tempoPercent: 50))
        }
        let prog = Recital.progress(p, records: records, calendar: Self.cal)!
        #expect(prog.trickySection == 1)
        let tasks = Recital.today(p, records: records, now: Self.day(2), calendar: Self.cal)
        #expect(tasks.first?.title.hasPrefix(secs[1].name) == true, "\(tasks.map(\.title))")
    }

    // MARK: Importing MusicXML

    @Test func importsATwoStaffPiece() throws {
        let result = try MusicXMLImport.lesson(from: Data(Self.sample.utf8), id: "my-test", fallbackTitle: "Untitled")
        let l = result.lesson
        #expect(l.title == "Little March")
        #expect(l.timeSignature == [3, 4])
        #expect(l.keySignature == 1)
        #expect(l.tempo == 96)
        #expect(l.hands == .both)
        #expect(l.problems().isEmpty, "\(l.problems())")
        // Pickup: a single quarter before bar 1, so the first bar starts with a half rest.
        let right = l.events.filter { $0.hand == .right }
        #expect(right.first?.isRest == true && right.first?.duration == 2)
        #expect(right[1].notes == [67] && right[1].beat == 2 && right[1].fingers == [1])
        // The chord (B + D) merges into one event.
        #expect(right.contains { $0.notes == [71, 74] })
        // Sixteenths survive.
        #expect(right.contains { $0.duration == 0.25 && $0.notes == [72] })
        // The tied note is struck once; its held part is a rest.
        let tied = right.filter { $0.notes == [79] }
        #expect(tied.count == 1)
        // Left hand: two voices on one staff merge into chords.
        let left = l.events.filter { $0.hand == .left }
        #expect(left.contains { $0.notes == [43, 55] })
        #expect(result.notes.contains { $0.contains("Tied") })
        #expect(result.notes.contains { $0.contains("Repeats") })
        // It lays out and the ear can play it through in wait mode.
        #expect(!WaitModeSession.steps(for: l).isEmpty)
        _ = ScoreLayout(lesson: l)
        // Once registered, sections of it work too.
        MyPieces.shared.add(l)
        defer { MyPieces.shared.remove(l.id) }
        #expect(LessonLibrary.lesson("my-test") == l)
        for s in Recital.sections(of: l) {
            #expect(LessonLibrary.lesson(Recital.sectionID(l.id, s, hand: .both))?.problems().isEmpty == true)
        }
    }

    @Test func rejectsFilesThatArentMusic() {
        #expect(throws: MusicXMLImport.Failure.notMusicXML) {
            try MusicXMLImport.lesson(from: Data("<html><body>hi</body></html>".utf8), id: "my-x", fallbackTitle: "x")
        }
        #expect(throws: MusicXMLImport.Failure.notMusicXML) {
            try MusicXMLImport.lesson(from: Data("not xml at all".utf8), id: "my-x", fallbackTitle: "x")
        }
        let empty = """
        <?xml version="1.0"?><score-partwise><part-list/><part id="P1"><measure number="1">
        <attributes><divisions>1</divisions></attributes>
        <note><rest/><duration>4</duration></note></measure></part></score-partwise>
        """
        #expect(throws: MusicXMLImport.Failure.noNotes) {
            try MusicXMLImport.lesson(from: Data(empty.utf8), id: "my-x", fallbackTitle: "x")
        }
    }

    /// An original little piece in G, 3/4, with a pickup, a chord, a
    /// sixteenth pair, a tie across the bar, a repeat and two voices in the
    /// left hand.
    static let sample = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">
    <score-partwise version="4.0">
      <work><work-title>Little March</work-title></work>
      <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
      <part id="P1">
        <measure number="0" implicit="yes">
          <attributes>
            <divisions>4</divisions>
            <key><fifths>1</fifths></key>
            <time><beats>3</beats><beat-type>4</beat-type></time>
            <staves>2</staves>
          </attributes>
          <direction><sound tempo="96"/></direction>
          <note><pitch><step>G</step><octave>4</octave></pitch><duration>4</duration><voice>1</voice><type>quarter</type><staff>1</staff>
            <notations><technical><fingering>1</fingering></technical></notations></note>
          <backup><duration>4</duration></backup>
          <note><rest/><duration>4</duration><voice>5</voice><staff>2</staff></note>
        </measure>
        <measure number="1">
          <note><pitch><step>B</step><octave>4</octave></pitch><duration>8</duration><voice>1</voice><staff>1</staff></note>
          <note><chord/><pitch><step>D</step><octave>5</octave></pitch><duration>8</duration><voice>1</voice><staff>1</staff></note>
          <note><pitch><step>C</step><octave>5</octave></pitch><duration>1</duration><voice>1</voice><staff>1</staff></note>
          <note><pitch><step>B</step><octave>4</octave></pitch><duration>1</duration><voice>1</voice><staff>1</staff></note>
          <note><pitch><step>A</step><octave>4</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>
          <backup><duration>12</duration></backup>
          <note><pitch><step>G</step><octave>3</octave></pitch><duration>12</duration><voice>5</voice><staff>2</staff></note>
          <backup><duration>12</duration></backup>
          <note><pitch><step>G</step><octave>2</octave></pitch><duration>12</duration><voice>6</voice><staff>2</staff></note>
        </measure>
        <measure number="2">
          <note><pitch><step>D</step><octave>5</octave></pitch><duration>4</duration><voice>1</voice><staff>1</staff></note>
          <note><pitch><step>G</step><octave>5</octave></pitch><duration>8</duration><tie type="start"/><voice>1</voice><staff>1</staff></note>
          <backup><duration>12</duration></backup>
          <note><pitch><step>D</step><octave>3</octave></pitch><duration>12</duration><voice>5</voice><staff>2</staff></note>
        </measure>
        <measure number="3">
          <note><pitch><step>G</step><octave>5</octave></pitch><duration>4</duration><tie type="stop"/><voice>1</voice><staff>1</staff></note>
          <note><pitch><step>F</step><alter>1</alter><octave>5</octave></pitch><duration>4</duration><voice>1</voice><staff>1</staff></note>
          <note><pitch><step>E</step><octave>5</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>
          <note><rest/><duration>2</duration><voice>1</voice><staff>1</staff></note>
          <backup><duration>12</duration></backup>
          <note><pitch><step>G</step><octave>3</octave></pitch><duration>12</duration><voice>5</voice><staff>2</staff></note>
          <barline location="right"><repeat direction="backward"/></barline>
        </measure>
      </part>
    </score-partwise>
    """
}

extension LessonPlaythroughTests {
    /// A synthetic kid plays an imported piece through the real ear, and
    /// each recital section of it.
    @Test func importedPieceAndItsSectionsPlayThrough() throws {
        let lesson = try MusicXMLImport.lesson(from: Data(RecitalTests.sample.utf8), id: "my-play", fallbackTitle: "x").lesson
        MyPieces.shared.add(lesson)
        defer { MyPieces.shared.remove(lesson.id) }
        var pieces = [lesson]
        for s in Recital.sections(of: lesson) {
            for h in [Hand.both, .right, .left] {
                if let l = LessonLibrary.lesson(Recital.sectionID(lesson.id, s, hand: h)) { pieces.append(l) }
            }
        }
        for piece in pieces {
            let r = Self.play(piece)
            #expect(r.session.isFinished, "\(piece.id) stuck at \(r.session.current)\n\(r.log.suffix(6).joined(separator: "\n"))")
            #expect(r.session.wrongAttempts == 0, "\(piece.id)")
        }
    }
}
