import Foundation
import Testing
@testable import PianoLessons

@Suite struct FirstSongTests {
    @Test func stayInCPositionWithTheRightFingers() {
        // Every note sits under one finger of the C position: the hand never moves.
        #expect(FirstSong.notes.allSatisfy { FirstSong.position[$0.midi] != nil })
        #expect(FirstSong.notes.map(\.finger).prefix(7) == [3, 2, 1, 2, 3, 3, 3])
        #expect(FirstSong.walk.allSatisfy { FirstSong.position[$0] != nil })
    }

    @Test func phrasesCoverTheWholeTuneInOrder() {
        var next = 0
        for p in FirstSong.phrases { #expect(p.lowerBound == next); next = p.upperBound }
        #expect(next == FirstSong.notes.count)
        // Eight bars of 4/4.
        #expect(FirstSong.notes.last.map { $0.beat + $0.beats } == 32)
        #expect(FirstSong.phraseNames.count == FirstSong.phrases.count)
    }

    @Test func playbackKeepsAMusicalTempo() {
        #expect(FirstSong.beatSeconds(fromGaps: [3, 3.5, 2.8]) == 0.55)    // very slow reader
        #expect(FirstSong.beatSeconds(fromGaps: [0.3, 0.3, 0.3]) == 0.4)   // speedy
        #expect(FirstSong.beatSeconds(fromGaps: []) == 0.5)
    }

    @Test func playbackHasTheWholeMelodyOverALeftHand() {
        let b = 0.5
        let p = FirstSong.playback(beatSeconds: b)
        let melody = p.filter { $0.index >= 0 }
        #expect(melody.map(\.midi) == FirstSong.notes.map(\.midi))
        let left = p.filter { $0.index < 0 }
        #expect(!left.isEmpty)
        // The left hand stays below middle C and inside the piano's range.
        #expect(left.allSatisfy { (31...59).contains($0.midi) })
        #expect(zip(p, p.dropFirst()).allSatisfy { $0.start <= $1.start })
        // Nothing rings past the last bar.
        #expect(p.allSatisfy { $0.start + $0.duration <= 32 * b + 1e-9 })
    }

    @Test func aBeginnerCanPlayItThroughTheEar() {
        // On the synthetic piano, through the same ear the app uses.
        let r = LessonPlaythroughTests.play(FirstSong.lesson)
        #expect(r.session.isFinished, "stuck at \(r.session.current)\n\(r.log.suffix(6).joined(separator: "\n"))")
        #expect(r.session.wrongAttempts == 0)
    }

    @Test func remembersWhoHasHadTheirFirstSong() {
        let defaults = UserDefaults(suiteName: "first-song-test")!
        let id = UUID()
        #expect(!FirstSong.isDone(for: id, in: defaults))
        FirstSong.markDone(for: id, in: defaults)
        #expect(FirstSong.isDone(for: id, in: defaults))
    }
}
