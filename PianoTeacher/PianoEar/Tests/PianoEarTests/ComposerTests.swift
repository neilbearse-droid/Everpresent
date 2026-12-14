import Foundation
import Testing
@testable import PianoEar
@testable import PianoLessons

struct ComposerTests {
    @Test func snapsAndFillsBars() {
        // C D E (quarters, a bit sloppy), then G held, in 4/4, 2 bars.
        let played = [Composer.Played(midi: 60, beat: 0.08), .init(midi: 62, beat: 0.93), .init(midi: 64, beat: 2.1),
                      .init(midi: 67, beat: 4.02)]
        let l = Composer.compose(played, title: "Mine", tempo: 80, beatsPerBar: 4, bars: 2, id: "my-song-test")
        #expect(l.problems().isEmpty, "\(l.problems())")
        let notes = l.events.filter { !$0.isRest }
        #expect(notes.map(\.beat) == [0, 1, 2, 4])
        #expect(notes.map { $0.notes } == [[60], [62], [64], [67]])
        #expect(notes.last?.duration == 4)
        #expect(l.hands == .right)
    }

    @Test func handsAndChordsAndOddTimes() {
        let played = [Composer.Played(midi: 48, beat: 0), .init(midi: 64, beat: 0.02), .init(midi: 67, beat: 0.05),
                      .init(midi: 50, beat: 1.4), .init(midi: 72, beat: 2.6)]
        for bpb in [3, 4] {
            let l = Composer.compose(played, title: "Mine", tempo: 90, beatsPerBar: bpb, bars: 4, id: "my-song-x")
            #expect(l.problems().isEmpty, "\(bpb): \(l.problems())")
            #expect(l.hands == .both)
            #expect(l.events.contains { $0.notes == [64, 67] })
        }
        // Nothing heard: a page of rests, still valid.
        let empty = Composer.compose([], title: "Quiet", tempo: 80, beatsPerBar: 4, bars: 4, id: "my-song-q")
        #expect(empty.problems().isEmpty)
        #expect(Composer.reaction(empty).contains("didn't hear"))
    }

    /// Random playing always gives a lesson we can draw, and it plays back
    /// on the synthetic piano.
    @Test func randomTunesAreAlwaysValid() {
        var rng = LessonRandom(seed: 7)
        for trial in 0..<200 {
            let bpb = trial % 2 == 0 ? 4 : 3
            let bars = 4
            var played: [Composer.Played] = []
            var b = Double(rng.next() % 3) * 0.25
            while b < Double(bpb * bars) {
                played.append(.init(midi: 55 + Int(rng.next() % 25), beat: b))
                b += [0.3, 0.5, 0.9, 1, 1.6, 2.2][Int(rng.next() % 6)]
            }
            let l = Composer.compose(played, title: "T", tempo: 80, beatsPerBar: bpb, bars: bars, id: "my-song-\(trial)")
            #expect(l.problems().isEmpty, "trial \(trial): \(l.problems())")
        }
    }
}
