import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PianoLessons

struct SheetScoreTests {
    @Test func pitchNames() {
        #expect(SheetScore.midi("C4") == 60)
        #expect(SheetScore.midi("F#4") == 66)
        #expect(SheetScore.midi("Bb3") == 58)
        #expect(SheetScore.midi("B♭3") == 58)
        #expect(SheetScore.midi("Cb5") == 71)
        #expect(SheetScore.midi("A0") == 21)
        #expect(SheetScore.midi("H4") == nil)
        #expect(SheetScore.name(70, flats: true) == "Bb4")
        #expect(SheetScore.midi(SheetScore.name(61, flats: false)) == 61)
    }

    static func q(_ n: String..., d: SheetScore.Length = .quarter, dot: Bool = false) -> SheetScore.Item {
        .init(notes: n, duration: d, dotted: dot)
    }

    @Test func buildsALessonWithPickupAndRepairs() {
        let score = SheetScore(title: "Test", tempo: 100, timeSignature: [3, 4], keySignature: 1, measures: [
            .init(right: [Self.q("D4")]),                                         // pickup
            .init(right: [Self.q("G4", d: .half), Self.q("A4")], left: [Self.q("G2", "D3", d: .half, dot: true)]),
            .init(right: [Self.q("B4"), Self.q("C5"), Self.q("D5"), Self.q("E5")]), // one beat too many
            .init(right: [Self.q("G4", d: .eighth)]),                            // short bar
        ])
        let built = score.lesson(id: "my-photo-test")
        #expect(built.lesson.problems().isEmpty, "\(built.lesson.problems())")
        let right = built.lesson.events.filter { $0.hand == .right && !$0.isRest }
        #expect(right.first?.beat == 2)      // pickup lands on beat 3
        #expect(right.map { $0.notes } == [[62], [67], [69], [71], [72], [74], [67]])
        #expect(built.notes.contains { $0.contains("pickup") })
        #expect(built.notes.contains { $0.contains("didn't fit") })
        #expect(built.lesson.hands == .both)
        // Every note maps back to its item.
        for (i, e) in built.lesson.events.enumerated() where !e.isRest {
            let ref = built.refs[i]
            #expect(ref != nil)
            if let ref { #expect(score.measures[ref.measure][ref.hand][ref.index].midi.sorted() == e.notes) }
        }
    }

    @Test func requestAndAnswer() throws {
        let page = ClaudeSheetReader.Page(data: Data([1, 2, 3]), mediaType: "image/jpeg")
        let request = try ClaudeSheetReader.request(pages: [page], apiKey: "test-key")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-key")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["fallbacks"] as? String == "default")
        let format = (body["output_config"] as? [String: Any])?["format"] as? [String: Any]
        #expect(format?["type"] as? String == "json_schema")

        let answer = SheetScore(title: "Minuet", tempo: 100, timeSignature: [3, 4], keySignature: 1,
                                measures: [.init(right: [Self.q("D5"), Self.q("G4"), Self.q("A4")], left: [Self.q("G3", d: .half, dot: true)])])
        let text = String(data: try JSONEncoder().encode(answer), encoding: .utf8)!
        let response: [String: Any] = ["stop_reason": "end_turn", "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": text]]]
        let score = try ClaudeSheetReader.score(from: try JSONSerialization.data(withJSONObject: response), status: 200)
        #expect(score == answer)
        #expect(throws: ClaudeSheetReader.Failure.declined) {
            try ClaudeSheetReader.score(from: try JSONSerialization.data(withJSONObject: ["stop_reason": "refusal", "content": []]), status: 200)
        }
        #expect(throws: ClaudeSheetReader.Failure.http(401, "bad")) {
            try ClaudeSheetReader.score(from: try JSONSerialization.data(withJSONObject: ["error": ["message": "bad"]]), status: 401)
        }
    }
}
