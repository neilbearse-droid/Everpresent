import Foundation
import Testing
@testable import PianoLessons

/// Note Sketch: pencil strokes in, notes out.
struct NoteSketchTests {
    typealias P = NoteSketch.Point

    /// An oval notehead loop, slightly tilted, like a kid draws it.
    func loop(_ cx: Double, _ cy: Double, w: Double = 1.3, h: Double = 0.95, turns: Double = 1.05) -> [P] {
        stride(from: 0.0, through: turns * 2 * .pi, by: 0.15).map { t in
            P(x: cx + cos(t) * w / 2 + sin(t) * 0.08, y: cy + sin(t) * h / 2)
        }
    }

    /// A filled notehead: a loop then a scribble inside it.
    func filled(_ cx: Double, _ cy: Double) -> [P] {
        var pts = loop(cx, cy)
        for i in 0..<14 {
            let x = cx + (i % 2 == 0 ? -0.5 : 0.5)
            pts.append(P(x: x, y: cy - 0.4 + Double(i) * 0.06))
        }
        return pts
    }

    func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [P] {
        (0...20).map { i in let t = Double(i) / 20; return P(x: x0 + (x1 - x0) * t, y: y0 + (y1 - y0) * t) }
    }

    @Test func pitchMapping() {
        #expect(SketchStaff.midi(ofStep: 0) == 77)      // F5, treble top line
        #expect(SketchStaff.midi(ofStep: 8) == 64)      // E4, treble bottom line
        #expect(SketchStaff.midi(ofStep: 10) == 60)     // middle C
        #expect(SketchStaff.midi(ofStep: 12) == 57)     // A3, bass top line
        #expect(SketchStaff.midi(ofStep: 20) == 43)     // G2, bass bottom line
        for s in SketchStaff.stepRange { #expect(SketchStaff.step(ofMidi: SketchStaff.midi(ofStep: s)) == s) }
        #expect(SketchStaff.ledgerSteps(for: 10) == [10])
        #expect(SketchStaff.ledgerSteps(for: -3) == [-2])
        #expect(SketchStaff.ledgerSteps(for: 8).isEmpty)
    }

    @Test func wholeNoteIsAnOpenLoop() {
        let r = NoteSketch.recognise([loop(5, 4)])
        #expect(r?.kind == .whole)
        #expect(r?.step == 8)                            // E4
    }

    @Test func halfNoteIsAnOpenLoopWithAStem() {
        let r = NoteSketch.recognise([loop(5, 3.5), line(5.6, 3.5, 5.6, 0.2)])
        #expect(r?.kind == .half)
        #expect(r?.step == 7)                            // F4, a space
    }

    @Test func quarterNoteIsFilledWithAStem() {
        let r = NoteSketch.recognise([filled(5, 2), line(4.4, 2, 4.4, 5.4)])
        #expect(r?.kind == .quarter)
        #expect(r?.step == 4)                            // B4
    }

    @Test func aDotIsAFilledHead() {
        let dot = (0..<6).map { P(x: 5 + Double($0) * 0.05, y: 5 + Double($0 % 2) * 0.05) }
        #expect(NoteSketch.recognise([dot, line(5.4, 5, 5.4, 1.8)])?.kind == .quarter)
    }

    @Test func eighthNoteHasAFlag() {
        let stem = line(5.6, 4, 5.6, 0.6)
        let flag = line(5.6, 0.6, 6.4, 1.6)
        let r = NoteSketch.recognise([filled(5, 4), stem, flag])
        #expect(r?.kind == .eighth)
    }

    @Test func eighthNoteWithAHookedStem() {
        let stem = line(5.6, 4, 5.6, 0.6) + line(5.6, 0.6, 6.5, 1.3)
        #expect(NoteSketch.recognise([filled(5, 4), stem])?.kind == .eighth)
    }

    @Test func headAndStemInOneStroke() {
        let one = loop(5, 4) + line(5.65, 4, 5.65, 0.5)
        let r = NoteSketch.recognise([one])
        #expect(r?.kind == .half)
        #expect(r?.step == 8)
    }

    @Test func bassClefNotes() {
        let r = NoteSketch.recognise([filled(5, 7), line(5.6, 7, 5.6, 3.6)])
        #expect(r?.step == 14)
        #expect(SketchStaff.midi(ofStep: r!.step) == 53)   // F3, the bass clef's own line
    }

    @Test func aLoneStemIsNotANote() {
        #expect(NoteSketch.recognise([line(5, 0, 5, 4)]) == nil)
        #expect(NoteSketch.recognise([]) == nil)
    }

    // MARK: Fix my tune

    func n(_ midi: Int, _ k: NoteSketch.Kind = .quarter) -> SketchNote { SketchNote(step: SketchStaff.step(ofMidi: midi), kind: k) }

    @Test func fixEndsOnHomeAndFillsTheBar() {
        let (tune, changes) = TuneSmith.fix([n(64), n(62), n(64), n(67), n(65), n(64)])
        #expect(tune.last?.midi == 60 || tune.last?.midi == 72)
        let total = tune.reduce(0) { $0 + $1.beats }
        #expect(total.truncatingRemainder(dividingBy: 4) == 0)
        #expect(changes.count >= 2)
    }

    @Test func fixBringsGiantLeapsCloser() {
        let (tune, _) = TuneSmith.fix([n(60), n(79), n(60), n(60, .whole)])
        #expect(abs(tune[1].midi - tune[0].midi) <= 9)
    }

    @Test func fixShortensNotesOverTheBarLine() {
        let (tune, _) = TuneSmith.fix([n(60), n(62), n(64), n(65, .half), n(60, .half)])
        var beat = 0.0
        for note in tune {
            let room = 4 - beat.truncatingRemainder(dividingBy: 4)
            #expect(note.beats <= room + 1e-9)
            beat += note.beats
        }
    }

    @Test func aFinishedTuneNeedsNoFix() {
        let (_, changes) = TuneSmith.fix([n(64), n(62), n(60, .half)])
        #expect(changes == ["Your tune already sounds great. Nothing to fix!"])
    }

    // MARK: Harmony

    @Test func harmonyFitsTheTune() {
        // Bar 1 outlines G-B-D, bar 2 ends home.
        let tune = [n(67), n(71), n(74), n(71), n(64), n(62), n(60, .half)]
        let chords = TuneSmith.harmony(tune)
        #expect(chords.map(\.name) == ["G", "C"])
        #expect(chords.allSatisfy { $0.notes.allSatisfy { (45...57).contains($0) } })
    }

    @Test func savedTuneIsAValidLesson() {
        let tune = [n(64), n(62), n(64, .half), n(67), n(65), n(64), n(62, .eighth), n(60, .eighth), n(60, .whole)]
        for harmony in [[], TuneSmith.harmony(tune)] {
            let lesson = TuneSmith.lesson(tune, harmony: harmony, id: "my-sketch", title: "Test")
            #expect(lesson.problems().isEmpty, "\(lesson.problems())")
            #expect(lesson.hands == (harmony.isEmpty ? .right : .both))
        }
        let demo = TuneSmith.demo(tune, harmony: TuneSmith.harmony(tune))
        #expect(demo.filter { $0.step >= 0 }.count == tune.count)
    }

    /// Wobbly hands, different sizes, both stem directions: still right
    /// nearly every time.
    @Test func messyHandwriting() {
        var rng = SplitMix(seed: 42)
        func r(_ a: Double, _ b: Double) -> Double { a + (b - a) * Double(rng.next() % 10_000) / 10_000 }
        func wobble(_ pts: [P], _ amount: Double) -> [P] { pts.map { P(x: $0.x + r(-amount, amount), y: $0.y + r(-amount, amount)) } }
        var right = 0, total = 0
        for i in 0..<400 {
            let kind = NoteSketch.Kind.allCases.filter { $0 != .dottedHalf }[i % 4]
            let scale = r(0.8, 1.35)
            let step = Int(r(-4, 22))
            let cx = r(3, 30), cy = SketchStaff.y(ofStep: step) + r(-0.18, 0.18)
            let up = i % 3 != 0
            let headW = 1.3 * scale, headH = 0.95 * scale
            let head = kind == .whole || kind == .half ? loop(cx, cy, w: headW, h: headH, turns: r(0.95, 1.15))
                                                       : filledScaled(cx, cy, scale)
            var strokes = [wobble(head, 0.06)]
            if kind != .whole {
                let x = up ? cx + headW / 2 : cx - headW / 2
                let tipY = up ? cy - r(3, 3.8) : cy + r(3, 3.8)
                let together = i % 5 == 0
                var stem = wobble(line(x, cy, x + r(-0.15, 0.15), tipY), 0.04)
                if kind == .eighth {
                    let hook = line(stem.last!.x, tipY, stem.last!.x + r(0.7, 1.1), tipY + (up ? r(0.8, 1.3) : -r(0.8, 1.3)))
                    if i % 2 == 0 { stem += hook } else { strokes.append(hook) }
                }
                if together { strokes[0] += stem } else { strokes.append(stem) }
            }
            total += 1
            if let got = NoteSketch.recognise(strokes), got.kind == kind, got.step == step { right += 1 }
        }
        #expect(Double(right) / Double(total) >= 0.9, "\(right) of \(total)")
        print("Messy handwriting: \(right) of \(total)")
    }

    func filledScaled(_ cx: Double, _ cy: Double, _ scale: Double) -> [P] {
        var pts = loop(cx, cy, w: 1.3 * scale, h: 0.95 * scale)
        for i in 0..<14 {
            pts.append(P(x: cx + (i % 2 == 0 ? -0.5 : 0.5) * scale, y: cy + (-0.4 + Double(i) * 0.06) * scale))
        }
        return pts
    }
}
