import Foundation
import Testing
@testable import PianoLessons

@Suite struct ConcertTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func plays(_ id: String, stars: Int, tempo: Int?, mode: String?, daysAgo: Double = 1) -> PlayRecord {
        PlayRecord(lessonID: id, date: now.addingTimeInterval(-daysAgo * 86_400), stars: stars, accuracy: Double(stars) / 3,
                   mode: mode, tempoPercent: tempo)
    }

    @Test func suggestsPolishedSongsFirstAndAlternatesPerformers() {
        let a = [plays("06-ode-to-joy", stars: 3, tempo: nil, mode: nil), plays("06-ode-to-joy", stars: 3, tempo: 100, mode: "play"),
                 plays("04-hot-cross-buns", stars: 2, tempo: nil, mode: nil), plays("01-middle-c", stars: 3, tempo: nil, mode: nil)]
        let picks = Concert.suggestions(a)
        #expect(picks.first == "06-ode-to-joy")
        #expect(!picks.contains("01-middle-c") || LessonLibrary.lesson("01-middle-c")?.kind == .song)
        let order = Concert.programme([(id: "1", name: "Sam", pieces: ["06-ode-to-joy", "04-hot-cross-buns"]),
                                       (id: "2", name: "Alex", pieces: ["29-minuet-in-g"])])
        #expect(order.map(\.performer) == ["Sam", "Alex", "Sam"])
        #expect(order.last?.pieceID == "06-ode-to-joy")     // the best piece closes
        #expect(order.first { $0.pieceID == "06-ode-to-joy" }?.composer?.contains("Beethoven") == true)
        var plan = ConcertPlan(date: now, items: order)
        #expect(plan.next?.performer == "Sam")
        for i in plan.items.indices { plan.items[i].played = true }
        #expect(plan.isFinished)
        #expect(Concert.programmeLines(plan).count == 3)
    }

    @Test func teacherReportSummarisesTheWeek() {
        var records = [plays("06-ode-to-joy", stars: 2, tempo: 75, mode: "play"), plays("06-ode-to-joy", stars: 3, tempo: 100, mode: "recital"),
                       plays("theory:prepB:3", stars: 2, tempo: nil, mode: "theory"), plays("dyn-echo", stars: 3, tempo: nil, mode: "dynamics"),
                       plays("06-ode-to-joy", stars: 1, tempo: nil, mode: nil, daysAgo: 20)]
        records[2].accuracy = 0.75
        let practice = [(date: now.addingTimeInterval(-86_400), seconds: 900.0), (date: now, seconds: 600.0)]
        let r = TeacherReport.build(name: "Sam", records: records, practice: practice, now: now)
        #expect(r.totalMinutes == 25 && r.daysPractised == 2)
        #expect(r.pieces.first?.title == LessonLibrary.lesson("06-ode-to-joy")?.title)
        #expect(r.pieces.first?.times == 2 && r.pieces.first?.speed == 100)
        #expect(r.theory == ["Preparatory B page 3: 6/8"])
        #expect(r.dynamics == ["Echo in the canyon: 3★"])
        #expect(r.mockRecitals.count == 1)
        #expect(r.text.contains("25 minutes on 2 of 7 days"))
    }
}
