import Testing
@testable import PianoLessons

@Suite struct TheoryTests {
    @Test(arguments: ExamLevel.allCases)
    func pagesAreFullValidAndRepeatable(_ level: ExamLevel) {
        for number in 1...30 {
            let page = Theory.page(level, number: number)
            #expect(page.count == Theory.questionsPerPage)
            #expect(page == Theory.page(level, number: number))
            for q in page {
                if let m = q.music { #expect(m.problems().isEmpty, "\(q.prompt) \(m.problems())") }
                switch q.answer {
                case .choice(let options, let correct):
                    #expect(options.count >= 2 && options.indices.contains(correct), "\(q.prompt)")
                    #expect(Set(options).count == options.count, "duplicate options: \(q.prompt) \(options)")
                    #expect(Theory.check(q, choice: correct))
                case .write(_, let notes, _):
                    #expect(Theory.check(q, written: notes))
                    #expect(notes.allSatisfy { [0, 2, 4, 5, 7, 9, 11].contains($0 % 12) })
                }
                #expect(!q.explanation.isEmpty)
            }
        }
    }

    @Test func answersAreActuallyRight() {
        // Name the note: the correct option is the note shown.
        for n in 1...20 {
            for q in Theory.page(.prepB, number: n) where q.kind == .nameNote {
                guard case .choice(let options, let correct) = q.answer, let m = q.music?.events.first?.notes.first else { continue }
                #expect(options[correct] == Theory.letter(m))
            }
            for q in Theory.page(.level2, number: n) where q.kind == .writeTriad {
                guard case .write(_, let notes, _) = q.answer else { continue }
                // Line-line-line or space-space-space: letters skip one.
                let letters = notes.map { Theory.letters.firstIndex(of: Theory.letter($0))! }
                #expect((letters[1] - letters[0] + 7) % 7 == 2 && (letters[2] - letters[1] + 7) % 7 == 2)
            }
        }
        let q = Theory.Question(id: "x", kind: .writeNote, prompt: "", music: nil, answer: .write(clef: .right, notes: [67], anyOctave: true), explanation: "e")
        #expect(Theory.check(q, written: [79]))
        #expect(!Theory.check(q, written: [69]))
        #expect(Theory.stars(right: 8, of: 8) == 3 && Theory.stars(right: 6, of: 8) == 2 && Theory.stars(right: 3, of: 8) == 0)
    }
}
