import Foundation
import Testing
@testable import PianoLessons

/// Quick marks: wobbly, kid-sized versions of each mark must read as the
/// right note type at the right pitch.
@Suite("Quick marks")
struct QuickMarksTests {
    typealias P = NoteSketch.Point

    struct Rng: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 1 }
    }

    static func wobble(_ s: [P], _ amount: Double, _ rng: inout Rng) -> [P] {
        s.map { P(x: $0.x + .random(in: -amount...amount, using: &rng), y: $0.y + .random(in: -amount...amount, using: &rng)) }
    }

    /// A circle (or `turns` of one) around (cx, cy), a bit oval, from a random start.
    static func loop(_ cx: Double, _ cy: Double, r: Double, turns: Double, _ rng: inout Rng) -> [P] {
        let start = Double.random(in: 0...(2 * .pi), using: &rng)
        let squash = Double.random(in: 0.75...1.25, using: &rng)
        let dir = Bool.random(using: &rng) ? 1.0 : -1.0
        let n = Int(40 * turns)
        return (0...n).map { i in
            let a = start + dir * 2 * .pi * turns * Double(i) / Double(n)
            return P(x: cx + r * squash * cos(a), y: cy + r / squash * sin(a))
        }
    }

    static func tick(_ vx: Double, _ vy: Double, size: Double, _ rng: inout Rng) -> [P] {
        let a = P(x: vx - size * 0.45, y: vy - size * 0.5)
        let c = P(x: vx + size * 0.6, y: vy - size * 1.1)
        let down = (0...8).map { i in P(x: a.x + (vx - a.x) * Double(i) / 8, y: a.y + (vy - a.y) * Double(i) / 8) }
        let up = (1...12).map { i in P(x: vx + (c.x - vx) * Double(i) / 12, y: vy + (c.y - vy) * Double(i) / 12) }
        return down + up
    }

    static func dot(_ x: Double, _ y: Double, _ rng: inout Rng) -> [P] {
        let n = Int.random(in: 1...6, using: &rng)
        return (0..<n).map { _ in P(x: x + .random(in: -0.15...0.15, using: &rng), y: y + .random(in: -0.15...0.15, using: &rng)) }
    }

    @Test func eachMarkReadsAsItsNoteAtTheRightPitch() {
        var rng = Rng(state: 42)
        var right = 0, total = 0
        var misses: [String] = []
        for _ in 0..<100 {
            for kind in NoteSketch.Kind.allCases {
                let step = Int.random(in: 0...20, using: &rng)
                let y = SketchStaff.y(ofStep: step)
                let x = Double.random(in: 8...30, using: &rng)
                let r = Double.random(in: 0.55...1.3, using: &rng)
                var strokes: [[P]]
                switch kind {
                case .quarter: strokes = [Self.dot(x, y, &rng)]
                case .eighth: strokes = [Self.tick(x, y, size: .random(in: 1.0...2.4, using: &rng), &rng)]
                case .half: strokes = [Self.loop(x, y, r: r, turns: .random(in: 0.95...1.15, using: &rng), &rng)]
                case .dottedHalf: strokes = [Self.loop(x, y, r: r, turns: 1.05, &rng), Self.dot(x + r + .random(in: 0.5...1.4, using: &rng), y, &rng)]
                case .whole: strokes = [Self.loop(x, y, r: r, turns: .random(in: 1.85...2.3, using: &rng), &rng)]
                }
                strokes = strokes.map { $0.count > 6 ? Self.wobble($0, 0.06, &rng) : $0 }
                total += 1
                let m = QuickMarks.read(strokes)
                if m?.kind == kind && m?.step == step { right += 1 }
                else if misses.count < 8 { misses.append("\(kind) at \(step) -> \(String(describing: m?.kind)) \(String(describing: m?.step))") }
            }
        }
        let rate = Double(right) / Double(total)
        #expect(rate >= 0.97, "\(right)/\(total)\n\(misses.joined(separator: "\n"))")
    }

    @Test func aStraightLineIsNotANote() {
        let line = (0...20).map { P(x: 5 + Double($0) * 0.2, y: 6) }
        #expect(QuickMarks.read([line]) == nil)
    }

    @Test func theGuideCoversEveryNoteType() {
        #expect(Set(QuickMarks.guide.map(\.kind)) == Set(NoteSketch.Kind.allCases))
    }
}
