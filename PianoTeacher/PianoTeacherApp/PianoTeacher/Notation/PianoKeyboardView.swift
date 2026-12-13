import PianoEar
import SwiftUI

/// A small on-screen keyboard. Shows the expected keys, what was heard and,
/// in EarLab, a per-key heat map.
struct PianoKeyboardView: View {
    /// Should start and end on white keys.
    var range: ClosedRange<Int> = 48...84
    var expected: Set<Int> = []
    var correct: Set<Int> = []
    var wrong: Set<Int> = []
    var showNames = true
    /// 0...1 per key (EarLab heat map), keyed by MIDI number.
    var heat: [Int: Double] = [:]

    var body: some View {
        Canvas { context, size in
            let whites = range.filter { !Piano.isBlack($0) }
            guard !whites.isEmpty else { return }
            let w = size.width / CGFloat(whites.count)
            let h = size.height
            var whiteX: [Int: CGFloat] = [:]
            for (i, m) in whites.enumerated() { whiteX[m] = CGFloat(i) * w }

            func fill(_ m: Int, black: Bool) -> Color {
                if correct.contains(m) { return .green }
                if wrong.contains(m) { return .orange }
                if expected.contains(m) { return .blue.opacity(0.75) }
                if let v = heat[m], v > 0.02 { return Color(hue: 0.0 + 0.15 * (1 - v), saturation: 0.9, brightness: 1).opacity(0.25 + 0.75 * v) }
                return black ? .black : .white
            }

            // Glossy keys: a soft vertical gradient, a highlighted key glows
            // in its colour, black keys get a shine along the top.
            for m in whites {
                let rect = CGRect(x: whiteX[m]!, y: 0, width: w, height: h).insetBy(dx: 0.75, dy: 0)
                let path = Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(bottomLeading: 7, bottomTrailing: 7))
                let colour = fill(m, black: false)
                let lit = colour != .white
                context.fill(path, with: .linearGradient(
                    Gradient(colors: lit ? [colour.opacity(0.65), colour] : [Color(white: 0.93), .white, Color(white: 0.97)]),
                    startPoint: CGPoint(x: rect.midX, y: 0), endPoint: CGPoint(x: rect.midX, y: h)))
                if lit {
                    var glow = context
                    glow.addFilter(.shadow(color: colour.opacity(0.8), radius: 10))
                    glow.fill(path, with: .color(colour.opacity(0.35)))
                }
                context.stroke(path, with: .color(.black.opacity(0.18)), lineWidth: 1)
                if showNames, m % 12 == 0 || expected.contains(m) || correct.contains(m) || wrong.contains(m) {
                    context.draw(Text(Piano.name(m)).font(.system(size: min(14, w * 0.4), weight: .bold, design: .rounded))
                                    .foregroundStyle(lit ? Color.white : Color.black.opacity(0.55)),
                                 at: CGPoint(x: rect.midX, y: h - 14))
                }
            }
            for m in range where Piano.isBlack(m) {
                guard let leftWhite = whiteX[m - 1] else { continue }
                let bw = w * 0.6
                let rect = CGRect(x: leftWhite + w - bw / 2, y: 0, width: bw, height: h * 0.62)
                let path = Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(bottomLeading: 5, bottomTrailing: 5))
                let colour = fill(m, black: true)
                let lit = colour != .black
                var shadowed = context
                shadowed.addFilter(.shadow(color: (lit ? colour : .black).opacity(lit ? 0.8 : 0.35), radius: lit ? 10 : 3, y: lit ? 0 : 2))
                shadowed.fill(path, with: .linearGradient(
                    Gradient(colors: lit ? [colour.opacity(0.75), colour] : [Color(white: 0.28), Color(white: 0.05)]),
                    startPoint: CGPoint(x: rect.midX, y: 0), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
                // Shine.
                let shine = CGRect(x: rect.minX + bw * 0.18, y: rect.minY + 2, width: bw * 0.64, height: rect.height * 0.55)
                context.fill(Path(roundedRect: shine, cornerRadius: 2),
                             with: .linearGradient(Gradient(colors: [.white.opacity(0.22), .white.opacity(0)]),
                                                   startPoint: CGPoint(x: shine.midX, y: shine.minY), endPoint: CGPoint(x: shine.midX, y: shine.maxY)))
                if showNames, expected.contains(m) || correct.contains(m) || wrong.contains(m) {
                    context.draw(Text(Piano.name(m)).font(.system(size: min(11, bw * 0.4), weight: .bold, design: .rounded)).foregroundStyle(.white),
                                 at: CGPoint(x: rect.midX, y: rect.maxY - 10))
                }
            }
        }
    }
}
