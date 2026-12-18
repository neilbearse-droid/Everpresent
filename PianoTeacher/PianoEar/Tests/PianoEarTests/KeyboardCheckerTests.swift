import Testing
@testable import PianoEar

@Suite struct KeyboardCheckerTests {
    @Test func singleNoteIsCorrectAtOnce() {
        var c = KeyboardChecker()
        c.expect([60])
        let r = c.noteOn(60, velocity: 90, at: 10)
        #expect(r?.0.isCorrect == true && r?.0.onsetTime == 10)
        // Only one verdict per expectation.
        #expect(c.noteOn(60, velocity: 90, at: 10.5) == nil)
    }

    @Test func chordWithinWindowCounts() {
        var c = KeyboardChecker()
        c.expect([60, 64, 67])
        #expect(c.noteOn(60, velocity: 80, at: 1.00) == nil)
        #expect(c.noteOn(64, velocity: 80, at: 1.05) == nil)
        let r = c.noteOn(67, velocity: 80, at: 1.12)
        #expect(r?.0.isCorrect == true && r?.0.onsetTime == 1.00)
    }

    @Test func slowChordIsNotTogether() {
        var c = KeyboardChecker()
        c.expect([60, 64])
        _ = c.noteOn(60, velocity: 80, at: 1.0)
        #expect(c.tick(now: 1.1) == nil)
        let miss = c.tick(now: 1.3)
        #expect(miss?.isCorrect == false && miss?.missing == [64] && miss?.matched == [60])
        // The second key alone, later, isn't the chord either.
        #expect(c.noteOn(64, velocity: 80, at: 1.5) == nil)
    }

    @Test func wrongKeyIsNamed() {
        var c = KeyboardChecker()
        c.expect([64])
        #expect(c.noteOn(65, velocity: 70, at: 2.0) == nil)
        let v = c.tick(now: 2.3)
        #expect(v?.wrong == [65] && v?.isCorrect == false)
        // Then the right key still counts.
        #expect(c.noteOn(64, velocity: 70, at: 2.6)?.0.isCorrect == true)
    }

    @Test func velocityBecomesLoudness() {
        var c = KeyboardChecker()
        c.expect([60])
        let soft = c.noteOn(60, velocity: 20, at: 0)!.1.peakDB
        c.expect([60])
        let loud = c.noteOn(60, velocity: 120, at: 1)!.1.peakDB
        #expect(loud > soft + 20)
    }

    @Test func nothingExpectedJudgesNothing() {
        var c = KeyboardChecker()
        c.expect([])
        #expect(c.noteOn(60, velocity: 80, at: 0) == nil)
        #expect(c.tick(now: 5) == nil)
    }
}
