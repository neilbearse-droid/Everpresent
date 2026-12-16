import Foundation

// Quick marks: a scribble alphabet for Note Sketch.
//
// Real notes are hard to read from ink: a filled head and a hollow one look
// alike with a thick marker, and stems and flags wander. Quick marks give
// each note type one simple shape that can't be mistaken for another, in
// the spirit of Palm's Graffiti handwriting:
//
//   tap (a dot)              quarter note     ♩   "one tap, one beat"
//   tick  ✓                  eighth note      ♪   "a quick flick"
//   circle  ○                half note
//   circle, then a dot       dotted half
//   round twice  ◎           whole note           "go round twice: twice as long"
//
// Where the mark sits on the staff is the pitch: the dot's centre, the
// circle's centre, or the tick's point. Units are staff spaces, as in
// `NoteSketch` (so a staff line to the next line is 1.0).

public enum QuickMarks {

    public struct Mark: Sendable, Equatable {
        public var kind: NoteSketch.Kind
        public var x: Double
        public var y: Double
        public var step: Int { SketchStaff.step(atY: y) }
    }

    /// The marks, for the on-screen guide.
    public static let guide: [(kind: NoteSketch.Kind, how: String)] = [
        (.quarter, "Tap a dot"),
        (.eighth, "Draw a tick ✓"),
        (.half, "Draw a circle"),
        (.dottedHalf, "Circle, then a dot"),
        (.whole, "Go round twice"),
    ]

    enum Shape: Equatable { case dot, tick, loop(turns: Double), other }

    /// Reads one note's worth of strokes. Nil when it isn't a quick mark.
    public static func read(_ strokes: [NoteSketch.Stroke]) -> Mark? {
        let strokes = strokes.filter { !$0.isEmpty }
        guard !strokes.isEmpty else { return nil }
        // The main mark is the biggest stroke; a dot after a circle adds the dot.
        let sized = strokes.map { (s: $0, size: extent($0)) }.sorted { $0.size > $1.size }
        let main = sized[0].s
        let extras = sized.dropFirst().map(\.s)

        switch shape(main) {
        case .dot:
            guard extras.isEmpty else { return nil }
            let c = centre(main)
            return Mark(kind: .quarter, x: c.x, y: c.y)
        case .tick:
            guard extras.allSatisfy({ shape($0) == .dot }) else { return nil }
            let v = vertex(main)
            return Mark(kind: .eighth, x: v.x, y: v.y)
        case .loop(let turns):
            let c = boxCentre(main)
            let dots = extras.filter { shape($0) == .dot }
            guard dots.count == extras.count else { return nil }
            if turns >= 1.6 { return Mark(kind: .whole, x: c.x, y: c.y) }
            // A dot just to the right makes it dotted.
            let r = extent(main) / 2
            if dots.contains(where: { centre($0).x > c.x && hypot(centre($0).x - c.x, centre($0).y - c.y) < r + 2.6 }) {
                return Mark(kind: .dottedHalf, x: c.x, y: c.y)
            }
            return dots.isEmpty ? Mark(kind: .half, x: c.x, y: c.y) : nil
        case .other:
            return nil
        }
    }

    // MARK: Shapes

    static func shape(_ s: NoteSketch.Stroke) -> Shape {
        let size = extent(s)
        let length = pathLength(s)
        if size < 0.9 && length < 2.0 { return .dot }
        let pts = resample(s, spacing: 0.12)
        guard pts.count >= 5 else { return size < 1.2 ? .dot : .other }
        let turning = abs(totalTurning(pts))
        let gap = hypot(s.last!.x - s.first!.x, s.last!.y - s.first!.y)
        let closed = gap < max(0.6, size * 0.45)
        if turning >= 1.4 * .pi || (closed && turning >= 1.1 * .pi) {
            return .loop(turns: turning / (2 * .pi))
        }
        // A tick: one sharp corner, two fairly straight arms.
        if !closed, turning < 1.2 * .pi, sharpestCorner(pts) > 0.95, size >= 0.6 {
            let v = vertex(s)
            let armA = hypot(v.x - s.first!.x, v.y - s.first!.y)
            let armB = hypot(v.x - s.last!.x, v.y - s.last!.y)
            if min(armA, armB) > 0.25 { return .tick }
        }
        return .other
    }

    // MARK: Geometry

    static func extent(_ s: NoteSketch.Stroke) -> Double {
        let xs = s.map(\.x), ys = s.map(\.y)
        return max((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    static func centre(_ s: NoteSketch.Stroke) -> NoteSketch.Point {
        let n = Double(max(1, s.count))
        return .init(x: s.map(\.x).reduce(0, +) / n, y: s.map(\.y).reduce(0, +) / n)
    }

    static func boxCentre(_ s: NoteSketch.Stroke) -> NoteSketch.Point {
        let xs = s.map(\.x), ys = s.map(\.y)
        return .init(x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, y: ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2)
    }

    static func pathLength(_ s: NoteSketch.Stroke) -> Double {
        zip(s, s.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The point farthest from the line joining the stroke's ends: a tick's corner.
    static func vertex(_ s: NoteSketch.Stroke) -> NoteSketch.Point {
        guard let a = s.first, let b = s.last else { return .init(x: 0, y: 0) }
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(1e-6, hypot(dx, dy))
        return s.max { abs(($0.x - a.x) * dy - ($0.y - a.y) * dx) / len < abs(($1.x - a.x) * dy - ($1.y - a.y) * dx) / len } ?? a
    }

    static func resample(_ s: NoteSketch.Stroke, spacing: Double) -> NoteSketch.Stroke {
        guard var prev = s.first else { return [] }
        var out = [prev]
        var carry = 0.0
        for p in s.dropFirst() {
            var d = hypot(p.x - prev.x, p.y - prev.y)
            var from = prev
            while carry + d >= spacing {
                let t = (spacing - carry) / d
                from = .init(x: from.x + (p.x - from.x) * t, y: from.y + (p.y - from.y) * t)
                out.append(from)
                d = hypot(p.x - from.x, p.y - from.y)
                carry = 0
            }
            carry += d
            prev = p
        }
        return out
    }

    /// Signed sum of direction changes along the stroke, in radians.
    static func totalTurning(_ pts: NoteSketch.Stroke) -> Double {
        var total = 0.0
        var last: Double?
        for (a, b) in zip(pts, pts.dropFirst()) {
            let angle = atan2(b.y - a.y, b.x - a.x)
            if let l = last {
                var d = angle - l
                while d > .pi { d -= 2 * .pi }
                while d < -.pi { d += 2 * .pi }
                total += d
            }
            last = angle
        }
        return total
    }

    /// The biggest change of direction over a short window, in radians.
    static func sharpestCorner(_ pts: NoteSketch.Stroke, window: Int = 3) -> Double {
        guard pts.count > window * 2 else { return 0 }
        var best = 0.0
        for i in window..<(pts.count - window) {
            let a = pts[i - window], b = pts[i], c = pts[i + window]
            let d1 = atan2(b.y - a.y, b.x - a.x), d2 = atan2(c.y - b.y, c.x - b.x)
            var d = d2 - d1
            while d > .pi { d -= 2 * .pi }
            while d < -.pi { d += 2 * .pi }
            best = max(best, abs(d))
        }
        return best
    }
}
