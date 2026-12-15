import PianoEar
import PianoLessons
import SwiftUI

/// How one lesson event is coloured on the score.
enum EventState: Hashable {
    /// `near`: Play mode, a little early or late. `missed`: Play mode.
    case upcoming, current, done, wrong, near, missed

    var colour: Color {
        switch self {
        case .upcoming: .primary
        case .current: .blue
        case .done: .green
        case .wrong: .orange
        case .near: .yellow
        case .missed: .red.opacity(0.55)
        }
    }

    var shading: GraphicsContext.Shading {
        self == .upcoming ? .foreground : .color(colour)
    }
}

/// A whole lesson on a grand staff, drawn from a `ScoreLayout`.
///
/// The clefs, key and time signature stay fixed at the left; the music
/// slides along so the current note sits about a third of the way across.
/// All positions come from `ScoreLayout` (in staff spaces and diatonic
/// steps), so this view only converts units and draws glyphs.
struct ScoreView: View {
    let layout: ScoreLayout
    /// Colour per event index; missing entries are `.upcoming`.
    var states: [Int: EventState] = [:]
    /// The event to keep in view.
    var focusEvent: Int?
    /// Play mode: the beat under the hit line. The music then glides
    /// continuously (no easing) and a hit line is drawn.
    var playheadBeat: Double?
    /// Tap on the music (the fix-up editor): the tap's position along the
    /// music in staff spaces, and whether it was on the treble staff.
    var onTap: ((_ x: Double, _ treble: Bool) -> Void)?

    var body: some View {
        GeometryReader { geo in
            let space = Self.space(for: geo.size.height, layout: layout)
            let visible = geo.size.width / space
            let hitX: Double = layout.headerWidth + (Double(visible) - layout.headerWidth) / 3
            let lineWidth: CGFloat = max(3, space * 0.25)
            let scroll = playheadBeat.map { layout.x(atBeat: $0) - hitX } ?? scrollOffset(visibleSpaces: visible)
            ZStack(alignment: .topLeading) {
                // Staff lines across the whole view, so they continue when the
                // music is scrolled in from the right or out to the left.
                Canvas { context, size in
                    Geometry(space: space, above: layout.spaceAbove).drawStaffLines(in: &context, from: 0, to: size.width)
                }
                if playheadBeat != nil {
                    // The hit line: a soft glowing bar; notes should sound
                    // as they cross it.
                    let x = CGFloat(hitX) * space
                    LinearGradient(colors: [.blue.opacity(0), .blue.opacity(0.16), .blue.opacity(0)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: space * 3.2, height: geo.size.height)
                        .offset(x: x - space * 1.6)
                    Capsule()
                        .fill(LinearGradient(colors: [.cyan, .blue, .indigo], startPoint: .top, endPoint: .bottom))
                        .frame(width: lineWidth, height: geo.size.height * 0.9)
                        .shadow(color: .blue.opacity(0.6), radius: 8)
                        .offset(x: x - lineWidth / 2, y: geo.size.height * 0.05)
                }

                Canvas { context, size in
                    drawMusic(Geometry(space: space, above: layout.spaceAbove), in: &context)
                }
                .frame(width: max(layout.width * space, geo.size.width), height: geo.size.height)
                .offset(x: -scroll * space)
                .animation(playheadBeat == nil ? .smooth(duration: 0.45) : nil, value: scroll)
                // Music fades in from the right edge and out under the clefs,
                // instead of sliding behind an opaque box.
                .mask(alignment: .leading) {
                    // Sized to the visible area: the canvas itself is as
                    // wide as the whole lesson.
                    HStack(spacing: 0) {
                        Color.clear.frame(width: layout.headerWidth * space)
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: space * 2)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: space * 2.5)
                    }
                    .frame(width: geo.size.width)
                }
                .allowsHitTesting(false)

                Canvas { context, _ in
                    drawHeader(Geometry(space: space, above: layout.spaceAbove), in: &context)
                }
                .frame(width: layout.headerWidth * space, height: geo.size.height)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let onTap else { return }
                let g = Geometry(space: space, above: layout.spaceAbove)
                let middle = (g.y(Double(ScoreLayout.bottomStep(.treble)), .treble) + g.y(Double(ScoreLayout.bottomStep(.bass) + 8), .bass)) / 2
                onTap(Double(location.x / space) + scroll, location.y < middle)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Music score")
    }

    /// The staff space that fits the height: the score is normally 22
    /// spaces tall, more when stacked chord fingers need the room.
    static func space(for height: CGFloat, layout: ScoreLayout) -> CGFloat {
        min(height / CGFloat(layout.height), 26)
    }

    /// How far (in staff spaces) the music is scrolled left.
    private func scrollOffset(visibleSpaces: Double) -> Double {
        guard layout.width > visibleSpaces, let focusEvent, let x = layout.eventX[focusEvent] else { return 0 }
        let target = x - layout.headerWidth - (visibleSpaces - layout.headerWidth) / 3
        return min(max(0, target), layout.width - visibleSpaces)
    }

    // MARK: - Drawing

    private func drawHeader(_ g: Geometry, in context: inout GraphicsContext) {
        // System line joining the staves at the very left.
        var bar = Path()
        bar.move(to: CGPoint(x: g.left, y: g.y(ScoreLayout.bottomStep(.treble) + 8, .treble)))
        bar.addLine(to: CGPoint(x: g.left, y: g.y(ScoreLayout.bottomStep(.bass), .bass)))
        context.stroke(bar, with: .foreground, lineWidth: g.lineWidth * 3)

        // Clefs: the G clef's origin sits on the G4 line, the F clef's on F3.
        let clefX = g.left + g.space * 0.8
        g.glyph(.gClef, x: clefX, y: g.y(32, .treble), in: &context, fallback: "𝄞")
        g.glyph(.fClef, x: clefX, y: g.y(24, .bass), in: &context, fallback: "𝄢")

        for mark in layout.keySignature {
            let glyph: MusicFont.Glyph = mark.accidental == .sharp ? .sharp : .flat
            g.glyph(glyph, x: mark.x * g.space, y: g.y(mark.step, mark.staff), in: &context,
                    fallback: mark.accidental == .sharp ? "♯" : "♭")
        }

        let ts = layout.timeSignature
        for staff in [ScoreLayout.Staff.treble, .bass] {
            let mid = ScoreLayout.middleStep(staff)
            g.number(ts.top, centreX: ts.x * g.space, y: g.y(mid + 2, staff), in: &context)
            g.number(ts.bottom, centreX: ts.x * g.space, y: g.y(mid - 2, staff), in: &context)
        }
    }

    private func drawMusic(_ g: Geometry, in context: inout GraphicsContext) {
        let s = g.space
        let topY = g.y(ScoreLayout.bottomStep(.treble) + 8, .treble)
        let bottomY = g.y(ScoreLayout.bottomStep(.bass), .bass)

        // Bar lines run through both staves.
        for x in layout.barlines {
            var p = Path()
            p.move(to: CGPoint(x: x * s, y: topY))
            p.addLine(to: CGPoint(x: x * s, y: bottomY))
            context.stroke(p, with: .foreground, lineWidth: g.lineWidth * 1.4)
        }
        // Final double bar: thin then thick.
        let fx = layout.finalBarline * s
        for (dx, w) in [(-s * 0.55, g.lineWidth * 1.4), (0, g.lineWidth * 5)] {
            var p = Path()
            p.move(to: CGPoint(x: fx + dx, y: topY))
            p.addLine(to: CGPoint(x: fx + dx, y: bottomY))
            context.stroke(p, with: .foreground, lineWidth: w)
        }

        // Soft highlight behind the current event.
        if let focusEvent, let x = layout.eventX[focusEvent], states[focusEvent] != .done {
            let rect = CGRect(x: x * s - s * 1.6, y: topY - s * 2.5, width: s * 3.2, height: bottomY - topY + s * 5)
            let colour: Color = states[focusEvent] == .wrong ? .orange : .blue
            context.fill(Path(roundedRect: rect, cornerRadius: s * 0.8), with: .color(colour.opacity(0.10)))
        }

        for rest in layout.rests {
            let shading = (states[rest.eventIndex] ?? .upcoming).shading
            let glyph: MusicFont.Glyph = switch rest.kind {
            case .whole: .restWhole
            case .half: .restHalf
            case .quarter: .restQuarter
            case .eighth: .rest8th
            case .sixteenth: .rest16th
            }
            let y = g.y(rest.step, rest.staff)
            if let p = MusicFont.path(glyph, staffSpace: s) {
                context.fill(p.path.offsetBy(dx: rest.x * s - p.width / 2, dy: y), with: shading)
                if rest.dotted { g.dot(x: rest.x * s + p.width / 2 + s * 0.4, y: g.y(rest.step + 1, rest.staff), shading: shading, in: &context) }
            }
        }

        // Leftmost head offset per event, so a chord's accidentals clear a
        // head that was moved to the left of a down stem.
        var leftShift: [Int: Double] = [:]
        for head in layout.heads { leftShift[head.eventIndex] = min(leftShift[head.eventIndex] ?? 0, head.xOffset) }

        for head in layout.heads {
            let shading = (states[head.eventIndex] ?? .upcoming).shading
            let x = (head.x + head.xOffset) * s
            let chordLeft = (head.x + (leftShift[head.eventIndex] ?? 0)) * s
            let y = g.y(head.step, head.staff)
            let headGlyph: MusicFont.Glyph = switch head.kind {
            case .whole: .noteheadWhole
            case .half: .noteheadHalf
            case .filled: .noteheadBlack
            }
            let headPath = MusicFont.path(headGlyph, staffSpace: s)
            let headWidth = headPath?.width ?? s * 1.18

            for ledger in head.ledgers {
                var p = Path()
                let ly = g.y(ledger, head.staff)
                p.move(to: CGPoint(x: x - headWidth * 0.8, y: ly))
                p.addLine(to: CGPoint(x: x + headWidth * 0.8, y: ly))
                context.stroke(p, with: .foreground, lineWidth: max(1, s * 0.16))
            }
            if let headPath {
                context.fill(headPath.path.offsetBy(dx: x - headWidth / 2, dy: y), with: shading)
            } else {
                let rect = CGRect(x: x - headWidth / 2, y: y - s / 2, width: headWidth, height: s)
                if head.kind == .filled {
                    context.fill(Path(ellipseIn: rect), with: shading)
                } else {
                    context.stroke(Path(ellipseIn: rect), with: shading, lineWidth: s * 0.2)
                }
            }
            if let accidental = head.accidental {
                let glyph: MusicFont.Glyph = switch accidental {
                case .sharp: .sharp
                case .flat: .flat
                case .natural: .natural
                }
                if let p = MusicFont.path(glyph, staffSpace: s) {
                    let column = CGFloat(head.accidentalColumn) * s * 1.1
                    context.fill(p.path.offsetBy(dx: chordLeft - headWidth / 2 - p.width - s * 0.25 - column, dy: y), with: shading)
                }
            }
            if head.dotted {
                // Dots sit in a space: a note on a line gets its dot just above.
                let dotStep = head.step % 2 == 0 ? head.step + 1 : head.step
                g.dot(x: x + headWidth / 2 + s * 0.45, y: g.y(dotStep, head.staff), shading: shading, in: &context)
            }
        }

        for stem in layout.stems {
            let shading = (states[stem.eventIndex] ?? .upcoming).shading
            let x = stem.x * s
            let from = g.y(stem.fromStep, stem.staff)
            let to = g.y(stem.toStep, stem.staff)
            var p = Path()
            p.move(to: CGPoint(x: x, y: from))
            p.addLine(to: CGPoint(x: x, y: to))
            context.stroke(p, with: shading, lineWidth: max(1, s * 0.12))
            if stem.flags > 0, let flag = MusicFont.path(stem.flags > 1 ? (stem.up ? .flag16thUp : .flag16thDown)
                                                         : (stem.up ? .flag8thUp : .flag8thDown), staffSpace: s) {
                context.fill(flag.path.offsetBy(dx: x - s * 0.06, dy: to), with: shading)
            }
        }

        for finger in layout.fingers {
            let state = states[finger.eventIndex] ?? .upcoming
            let colour: Color = state == .upcoming ? .secondary : state.colour
            context.draw(Text("\(finger.number)").font(.system(size: s * 1.25, weight: .bold, design: .rounded)).foregroundStyle(colour),
                         at: CGPoint(x: finger.x * s, y: g.y(finger.step, finger.staff)))
        }

        // Dynamics (p, mf, ff…) between the staves, in the music font where
        // it has the letters; "cresc." and "dim." in italics.
        let middleY = (g.trebleBottomY + g.bassBottomY - 4 * s) / 2 + s * 0.6
        for mark in layout.dynamics {
            let letters: [MusicFont.Glyph]? = mark.text.allSatisfy({ "pmf".contains($0) })
                ? mark.text.map { $0 == "p" ? .dynamicPiano : $0 == "m" ? .dynamicMezzo : .dynamicForte } : nil
            if let letters, letters.allSatisfy({ MusicFont.path($0, staffSpace: s) != nil }) {
                var x = mark.x * s - s * 0.3
                for l in letters {
                    let glyph = MusicFont.path(l, staffSpace: s)!
                    context.fill(glyph.path.offsetBy(dx: x, dy: middleY), with: .foreground)
                    x += glyph.width * 0.92
                }
            } else {
                context.draw(Text(mark.text).font(.system(size: s * 1.5, weight: .bold, design: .serif).italic()),
                             at: CGPoint(x: mark.x * s + s * 0.6, y: middleY - s * 0.5), anchor: .leading)
            }
        }
    }

    /// Converts layout units to points.
    struct Geometry {
        let space: CGFloat
        /// Staff spaces above the treble staff's top line.
        var above: Double = 4
        var left: CGFloat { space * 0.4 }
        var lineWidth: CGFloat { max(1, space * 0.1) }

        // Treble top line `above` spaces down, 5 spaces between the staves.
        var trebleBottomY: CGFloat { CGFloat(above + 4) * space }
        var bassBottomY: CGFloat { trebleBottomY + 9 * space }

        func y(_ step: Double, _ staff: ScoreLayout.Staff) -> CGFloat {
            let bottomY = staff == .treble ? trebleBottomY : bassBottomY
            return bottomY - CGFloat(step - Double(ScoreLayout.bottomStep(staff))) * space / 2
        }
        func y(_ step: Int, _ staff: ScoreLayout.Staff) -> CGFloat { y(Double(step), staff) }

        func drawStaffLines(in context: inout GraphicsContext, from x0: CGFloat, to x1: CGFloat) {
            for staff in [ScoreLayout.Staff.treble, .bass] {
                for line in 0..<5 {
                    let ly = y(ScoreLayout.bottomStep(staff) + 2 * line, staff)
                    var p = Path()
                    p.move(to: CGPoint(x: x0, y: ly))
                    p.addLine(to: CGPoint(x: x1, y: ly))
                    context.stroke(p, with: .foreground, lineWidth: lineWidth)
                }
            }
        }

        func glyph(_ glyph: MusicFont.Glyph, x: CGFloat, y: CGFloat, in context: inout GraphicsContext, fallback: String) {
            if let p = MusicFont.path(glyph, staffSpace: space) {
                context.fill(p.path.offsetBy(dx: x, dy: y), with: .foreground)
            } else {
                context.draw(Text(fallback).font(.system(size: space * 3)), at: CGPoint(x: x + space, y: y))
            }
        }

        /// A time-signature number centred on `centreX`.
        func number(_ n: Int, centreX: CGFloat, y: CGFloat, in context: inout GraphicsContext) {
            let digits = String(n).compactMap { $0.wholeNumberValue }.compactMap { MusicFont.path(.timeSigDigit($0), staffSpace: space) }
            guard !digits.isEmpty else {
                context.draw(Text("\(n)").font(.system(size: space * 2.2, weight: .heavy, design: .serif)), at: CGPoint(x: centreX, y: y))
                return
            }
            var x = centreX - digits.reduce(0) { $0 + $1.width } / 2
            for d in digits {
                context.fill(d.path.offsetBy(dx: x, dy: y), with: .foreground)
                x += d.width
            }
        }

        func dot(x: CGFloat, y: CGFloat, shading: GraphicsContext.Shading, in context: inout GraphicsContext) {
            let r = space * 0.2
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: shading)
        }
    }
}
