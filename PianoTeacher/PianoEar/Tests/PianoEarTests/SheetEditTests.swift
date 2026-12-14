import Testing
@testable import PianoLessons

@Suite struct SheetEditTests {
    func score() -> SheetScore {
        SheetScore(title: "T", tempo: 90, timeSignature: [4, 4], keySignature: 0, measures: [
            .init(right: [.init(notes: ["C4"], duration: .quarter), .init(notes: ["D4"], duration: .quarter),
                          .init(notes: ["E4"], duration: .half)],
                  left: [.init(notes: ["C3", "G3"], duration: .whole)]),
            .init(right: [.init(notes: ["G4"], duration: .whole)]),
        ])
    }

    @Test func readingOrderAndDescribe() {
        let s = score()
        #expect(s.refs.count == 5)
        #expect(s.refs[3].hand == .left)
        #expect(s.describe(s.refs[3]) == "C3 + G3, whole note")
        #expect(s.problems(inBar: 0).isEmpty)
    }

    @Test func editsChangeTheNoteAndStayValid() {
        var s = score()
        let r = s.refs[0]
        s.apply(.shift(2), at: r)
        #expect(s.item(r)?.notes == ["D4"])
        s.apply(.shift(-13), at: r)
        #expect(s.item(r)?.midi == [49])
        s.apply(.longer, at: r)
        #expect(s.problems(inBar: 0)[.right] == 5)
        s.apply(.shorter, at: r)
        s.apply(.toggleDot, at: r)
        #expect(s.item(r)?.beats == 1.5)
        s.apply(.addAbove(4), at: r)
        #expect(s.item(r)?.midi.count == 2)
        s.apply(.removeTop, at: r)
        #expect(s.item(r)?.midi == [49])
        let d = s.apply(.duplicate, at: r)
        #expect(d?.index == 1 && s.measures[0].right.count == 4)
        let after = s.apply(.delete, at: d!)
        #expect(after?.index == 1 && s.measures[0].right.count == 3)
        s.apply(.makeRest, at: r)
        #expect(s.item(r)?.isRest == true)
    }

    @Test func barsCanBeAddedAndRemoved() {
        var s = score()
        let new = s.apply(.addBar, at: s.refs[0])
        #expect(s.measures.count == 3 && new?.measure == 1)
        #expect(s.measures[1].right.reduce(0) { $0 + $1.beats } == 4)
        #expect(s.measures[1].left.reduce(0) { $0 + $1.beats } == 4)
        s.apply(.deleteBar, at: new!)
        #expect(s.measures.count == 2)
        let built = s.lesson(id: "my-photo-x")
        #expect(built.lesson.problems().isEmpty)
    }
}
