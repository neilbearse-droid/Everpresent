import Foundation
import Testing
@testable import PianoLessons

struct ThenAndNowTests {
    static let day: TimeInterval = 86_400

    @Test func pairsNeedTwoDays() {
        let now = Date()
        let takes = [
            ThenAndNow.TakeInfo(pieceID: "06-ode-to-joy", date: now.addingTimeInterval(-20 * Self.day)),
            ThenAndNow.TakeInfo(pieceID: "06-ode-to-joy", date: now.addingTimeInterval(-5 * Self.day)),
            ThenAndNow.TakeInfo(pieceID: "06-ode-to-joy", date: now),
            ThenAndNow.TakeInfo(pieceID: "04-hot-cross-buns", date: now),
        ]
        let pairs = ThenAndNow.pairs(takes)
        #expect(pairs.count == 1)
        #expect(pairs.first?.days == 20)
        #expect(ThenAndNow.pieceID(fromTake: ThenAndNow.takeID("x")) == "x")
    }

    @Test func suggestsDayOneThenANowTake() {
        let now = Date()
        let played = [PlayRecord(lessonID: "06-ode-to-joy", date: now, stars: 2)]
        let first = ThenAndNow.suggestion(records: played, takes: [], today: now)
        #expect(first?.pieceID == "06-ode-to-joy")
        let old = [ThenAndNow.TakeInfo(pieceID: "06-ode-to-joy", date: now.addingTimeInterval(-15 * Self.day))]
        let again = ThenAndNow.suggestion(records: played, takes: old, today: now)
        #expect(again?.pieceID == "06-ode-to-joy")
        #expect(again?.reason.contains("again") == true)
        let recent = [ThenAndNow.TakeInfo(pieceID: "06-ode-to-joy", date: now.addingTimeInterval(-2 * Self.day))]
        #expect(ThenAndNow.suggestion(records: played, takes: recent, today: now) == nil)
    }

    @Test func badges() {
        let now = Date()
        let records = [
            PlayRecord(lessonID: ThenAndNow.takeID("06-ode-to-joy"), date: now.addingTimeInterval(-15 * Self.day), mode: "take"),
            PlayRecord(lessonID: ThenAndNow.takeID("06-ode-to-joy"), date: now, mode: "take"),
        ]
        let facts = AchievementFacts(records: records, streak: 0)
        #expect(Achievements.all.first { $0.id == "take-1" }!.test(facts))
        #expect(Achievements.all.first { $0.id == "take-story" }!.test(facts))
    }
}
