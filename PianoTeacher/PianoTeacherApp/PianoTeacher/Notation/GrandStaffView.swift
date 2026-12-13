import PianoEar
import SwiftUI

/// How a note on the staff should be coloured.
enum NoteMark: Hashable {
    case normal, correct, wrong
}

struct StaffNote: Hashable {
    var midi: Int
    var mark: NoteMark = .normal
    /// Spell black keys as flats (Bb) instead of sharps (A#).
    var preferFlat = false
    /// Force a staff; nil puts middle C and above on the treble staff.
    var onTrebleStaff: Bool?
}

/// A grand staff (treble + bass) drawn with Canvas and Bravura glyphs.
///
/// Phase 1 draws whole notes only. Each element of `chords` is drawn at its
/// own horizontal position, left to right.
struct GrandStaffView: View {
    var chords: [[StaffNote]]
    /// Largest staff space in points (bigger draws bigger notes).
    var maxSpace: CGFloat = 22

    var body: some View {
        Canvas { context, size in
            // Total height is about 21 staff spaces (see layout below).
            let space = min(size.height / 21, maxSpace)
            let layout = StaffLayout(space: space, size: size)
            layout.drawStaves(in: &context)
            guard !chords.isEmpty else { return }
            let first = layout.firstNoteX
            let step = chords.count > 1 ? (size.width - first - 3 * space) / CGFloat(chords.count - 1) : 0
            for (i, chord) in chords.enumerated() {
                let x = chords.count == 1 ? (first + size.width) / 2 - space * 2 : first + CGFloat(i) * step
                for note in chord { layout.draw(note, atX: x, in: &context) }
            }
        }
        .accessibilityLabel(chords.map { $0.map { Piano.name($0.midi) }.joined(separator: " and ") }.joined(separator: ", "))
    }
}

/// Geometry of the grand staff. Positions are diatonic steps: C4 is 28, each
/// line or space is one step (half a staff space).
struct StaffLayout {
    let space: CGFloat
    let size: CGSize

    var trebleTop: CGFloat { 4 * space }
    var trebleBottom: CGFloat { trebleTop + 4 * space }    // E4 line
    var bassTop: CGFloat { trebleBottom + 5 * space }      // A3 line
    var bassBottom: CGFloat { bassTop + 4 * space }        // G2 line
    var left: CGFloat { space }
    var firstNoteX: CGFloat { left + 6 * space }

    static let trebleBottomStep = 30   // E4
    static let bassBottomStep = 18     // G2

    static func diatonicStep(_ midi: Int, preferFlat: Bool) -> Int {
        let sharpLetters = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6]
        let flatLetters = [0, 1, 1, 2, 2, 3, 4, 4, 5, 5, 6, 6]
        let pc = ((midi % 12) + 12) % 12
        let octave = midi / 12 - 1
        let letter = (preferFlat ? flatLetters : sharpLetters)[pc]
        return octave * 7 + letter
    }

    func y(step: Int, treble: Bool) -> CGFloat {
        treble ? trebleBottom - CGFloat(step - Self.trebleBottomStep) * space / 2
               : bassBottom - CGFloat(step - Self.bassBottomStep) * space / 2
    }

    func drawStaves(in context: inout GraphicsContext) {
        let lineWidth = max(1, space * 0.1)
        let right = size.width - space
        for i in 0..<5 {
            for top in [trebleTop, bassTop] {
                var p = Path()
                p.move(to: CGPoint(x: left, y: top + CGFloat(i) * space))
                p.addLine(to: CGPoint(x: right, y: top + CGFloat(i) * space))
                context.stroke(p, with: .foreground, lineWidth: lineWidth)
            }
        }
        // System barline joining the two staves.
        var bar = Path()
        bar.move(to: CGPoint(x: left, y: trebleTop))
        bar.addLine(to: CGPoint(x: left, y: bassBottom))
        context.stroke(bar, with: .foreground, lineWidth: lineWidth * 3)

        // Clefs: the G clef's origin sits on the G4 line, the F clef's on F3.
        let clefX = left + space * 0.8
        if let g = MusicFont.path(.gClef, staffSpace: space) {
            context.fill(g.path.offsetBy(dx: clefX, dy: trebleBottom - space), with: .foreground)
        } else {
            context.draw(Text("G").font(.system(size: space * 3)), at: CGPoint(x: clefX + space, y: trebleBottom - 2 * space))
        }
        if let f = MusicFont.path(.fClef, staffSpace: space) {
            context.fill(f.path.offsetBy(dx: clefX, dy: bassBottom - 3 * space), with: .foreground)
        } else {
            context.draw(Text("F").font(.system(size: space * 3)), at: CGPoint(x: clefX + space, y: bassBottom - 2 * space))
        }
    }

    func draw(_ note: StaffNote, atX x: CGFloat, in context: inout GraphicsContext) {
        let treble = note.onTrebleStaff ?? (note.midi >= 60)
        let step = Self.diatonicStep(note.midi, preferFlat: note.preferFlat)
        let noteY = y(step: step, treble: treble)
        let shading: GraphicsContext.Shading = switch note.mark {
        case .normal: .foreground
        case .correct: .color(.green)
        case .wrong: .color(.orange)
        }

        // Ledger lines.
        let headWidth = space * 1.7
        let ledgerHalf = headWidth * 0.8
        let bottom = treble ? Self.trebleBottomStep : Self.bassBottomStep
        let top = bottom + 8
        var ledgers: [Int] = []
        if step <= bottom - 2 { ledgers = Array(stride(from: bottom - 2, through: step, by: -2)) }
        if step >= top + 2 { ledgers = Array(stride(from: top + 2, through: step, by: 2)) }
        for l in ledgers {
            var p = Path()
            let ly = self.y(step: l, treble: treble)
            p.move(to: CGPoint(x: x - ledgerHalf, y: ly))
            p.addLine(to: CGPoint(x: x + ledgerHalf, y: ly))
            context.stroke(p, with: .foreground, lineWidth: max(1, space * 0.16))
        }

        // Notehead, centred on x.
        if let head = MusicFont.path(.noteheadWhole, staffSpace: space) {
            context.fill(head.path.offsetBy(dx: x - head.width / 2, dy: noteY), with: shading)
        } else {
            let rect = CGRect(x: x - headWidth / 2, y: noteY - space / 2, width: headWidth, height: space)
            context.stroke(Path(ellipseIn: rect), with: shading, lineWidth: space * 0.2)
        }

        // Accidental for black keys.
        if Piano.isBlack(note.midi) {
            let glyph: MusicFont.Glyph = note.preferFlat ? .flat : .sharp
            if let acc = MusicFont.path(glyph, staffSpace: space) {
                context.fill(acc.path.offsetBy(dx: x - headWidth / 2 - acc.width - space * 0.3, dy: noteY), with: shading)
            } else {
                context.draw(Text(note.preferFlat ? "♭" : "♯").font(.system(size: space * 2)),
                             at: CGPoint(x: x - headWidth, y: noteY))
            }
        }
    }
}
