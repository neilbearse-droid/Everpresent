import Testing
@testable import PianoLessons

@Suite struct HandPositionTests {
    @Test func odeToJoyStartsWithThumbOnMiddleC() throws {
        let ode = try #require(LessonLibrary.lesson("06-ode-to-joy"))
        let start = HandPosition.start(of: ode)
        #expect(start.first?.hand == .right)
        #expect(start.first?.thumb == 60)
        #expect(start.first?.keys == [60, 62, 64, 65, 67])
        #expect(HandPosition.instruction(start) == "Right thumb on middle C.")
    }

    @Test func leftHandIsTaughtByThePinky() {
        let p = HandPosition.implied(hand: .left, note: 48, finger: 5)!
        #expect(p.thumb == 55)
        #expect(p.sentence == "Left pinky on the C below middle C, thumb on the G below middle C")
    }

    @Test func blackKeysAndNames() {
        let p = HandPosition.implied(hand: .right, note: 66, finger: 4)!   // F♯ with finger 4: G position? thumb on C♯-ish → white C
        #expect(HandPosition.isWhite(p.thumb))
        #expect(HandPosition.describe(67) == "the G above middle C")
        #expect(HandPosition.describe(48) == "the C below middle C")
        #expect(HandPosition.describe(76) == "high E")
    }

    @Test func everyFingeredLessonHasAStartingPosition() {
        var missing: [String] = []
        for l in LessonLibrary.all where l.events.contains(where: { $0.fingers != nil }) {
            if HandPosition.start(of: l).isEmpty { missing.append(l.id) }
        }
        #expect(missing.isEmpty, "\(missing)")
    }

    @Test func positionsAreSensible() {
        // Every thumb sits within the piano and every move is a real change.
        for l in LessonLibrary.all {
            for (_, moves) in HandPosition.plan(for: l) {
                for (a, b) in zip(moves, moves.dropFirst()) { #expect(a.position.thumb != b.position.thumb) }
                for m in moves { #expect((21...108).contains(m.position.thumb)) }
            }
        }
    }
}
