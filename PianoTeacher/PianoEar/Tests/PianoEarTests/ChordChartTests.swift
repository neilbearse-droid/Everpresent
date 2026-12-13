import Foundation
import Testing
@testable import PianoEar
import PianoSynth
@testable import PianoLessons

/// The Song Book: chord symbols are read the way musicians write them,
/// voicings are close and smooth, and the ear hears every starter chart.
struct ChordChartTests {
    @Test func readsChordSymbols() {
        func p(_ s: String) -> ChordSymbol? { ChordSymbol.parse(s) }
        #expect(p("C")?.pitchClasses == [0, 4, 7])
        #expect(p("Am")?.pitchClasses == [9, 0, 4])
        #expect(p("F#m")?.name == "F♯m")
        #expect(p("Bb")?.name == "B♭")
        #expect(p("Bb")?.root == 10)
        #expect(p("G7")?.quality == .dominant7)
        #expect(p("Cmaj7")?.quality == .major7)
        #expect(p("Dm7")?.quality == .minor7)
        #expect(p("Esus4")?.pitchClasses == [4, 9, 11])
        #expect(p("Bdim")?.quality == .diminished)
        #expect(p("D/F#")?.bass == 6)
        #expect(p("D/F#")?.name == "D/F♯")
        #expect(p("C♯m")?.root == 1)
        #expect(p("E5")?.pitchClasses == [4, 11])
        #expect(p("Cadd9")?.quality == .major && p("Cadd9")?.simplified == true)
        #expect(p("Am9")?.quality == .minor7)
        #expect(p("H") == nil && p("hello") == nil && p("") == nil && p("C/") == nil)
    }

    @Test func readsWholeCharts() {
        let chart = ChordCharts.parse("Verse: C G | Am F x2\nChorus: F G C C\nN.C. Zzz")
        #expect(chart.chords.map(\.name) == ["C", "G", "Am", "F", "C", "G", "Am", "F", "F", "G", "C", "C"])
        #expect(chart.unknown == ["Zzz"])
        // Transposing and writing back round-trips.
        let up = chart.chords.map { $0.transposed(2) }
        #expect(ChordCharts.parse(ChordCharts.text(up)).chords.map(\.name) == up.map(\.name))
        #expect(up.first?.name == "D")
    }

    @Test(arguments: ChordSymbol.Quality.allCases)
    func everyChordHasAVoicingInEveryKey(_ quality: ChordSymbol.Quality) {
        for root in 0..<12 {
            let chord = ChordSymbol(root: root, quality: quality)
            let options = ChordCharts.candidates(chord)
            #expect(!options.isEmpty, "\(chord.name)")
            for v in options {
                #expect(Set(v.map { $0 % 12 }) == Set(chord.pitchClasses))
                #expect(v.last! - v.first! < 12, "close position")
                #expect(ChordCharts.rightHand.contains(v.first!) && ChordCharts.rightHand.contains(v.last!))
            }
        }
    }

    @Test func voicingsMoveLikeAPianist() {
        let chords = ChordCharts.parse("C G Am F C").chords
        let v = ChordCharts.voicings(chords)
        // C, then G with B on the bottom (not a jump up to G4-B4-D5).
        #expect(v[0] == [60, 64, 67])
        #expect(v[1] == [59, 62, 67])
        // No chord change moves the hand more than a few semitones per finger.
        for (a, b) in zip(v, v.dropFirst()) {
            #expect(zip(a, b).allSatisfy { abs($0 - $1) <= 5 }, "\(a) -> \(b)")
        }
    }

    @Test func chartRunScoresFairly() {
        var run = ChartRun(chords: ChordCharts.parse("C G Am F").chords, passes: 2)
        #expect(run.total == 8 && run.current?.name == "C" && run.next?.name == "G")
        run.missed(); run.played()
        while !run.isFinished { run.played() }
        #expect(run.cleanChords == 7 && run.mistakes == 1)
        #expect(run.stars == 2 || run.stars == 3)
        #expect(run.xp == 5 + 14)
    }

    /// Every starter chart reads cleanly, and a kid playing its voicings is
    /// heard chord by chord with no false "wrong".
    @Test(arguments: ChordCharts.starters.map(\.id))
    func starterChartsPlayThroughTheEar(_ id: String) {
        let starter = ChordCharts.starters.first { $0.id == id }!
        let chart = ChordCharts.parse(starter.chords)
        #expect(chart.unknown.isEmpty && !chart.chords.isEmpty)
        let voicings = ChordCharts.voicings(chart.chords)
        var lesson = TeacherTests.lesson("learn-chord-symbols")
        lesson.events = voicings.enumerated().map { i, v in
            LessonEvent(beat: Double(i) * 2, duration: 2, notes: v, hand: .right)
        }
        let r = LessonPlaythroughTests.play(lesson, gap: 0.9, seed: 5)
        #expect(r.session.isFinished, "\(id) stuck at \(r.session.current)\n\(r.log.suffix(4).joined(separator: "\n"))")
        #expect(r.session.wrongAttempts == 0, "\(id): false wrong\n\(r.log.joined(separator: "\n"))")
    }

    @Test func songBookCountsForQuestsAndBadges() {
        let day = Date()
        let recs = ["a", "b", "c"].map { PlayRecord(lessonID: "songbook:\($0)", date: day, xp: 10, mode: "songbook") }
        #expect(recs.allSatisfy { !$0.isLesson && $0.isPlaying })
        #expect(Quest(kind: .songBook, target: 1, reward: 15).isDone(today: recs, everBefore: []))
        let ids = Set(Achievements.earned(AchievementFacts(records: recs, streak: 0)).map(\.id))
        #expect(ids.contains("chart-reader") && !ids.contains("first-lesson"))
    }
}
