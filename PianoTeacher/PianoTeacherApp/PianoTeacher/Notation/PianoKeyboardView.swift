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

            for m in whites {
                let rect = CGRect(x: whiteX[m]!, y: 0, width: w, height: h).insetBy(dx: 0.5, dy: 0)
                let path = Path(roundedRect: rect, cornerRadius: 4)
                context.fill(path, with: .color(fill(m, black: false)))
                context.stroke(path, with: .color(.gray), lineWidth: 1)
                if showNames, m % 12 == 0 || expected.contains(m) || correct.contains(m) || wrong.contains(m) {
                    context.draw(Text(Piano.name(m)).font(.system(size: min(14, w * 0.4), weight: .semibold)).foregroundStyle(.black),
                                 at: CGPoint(x: rect.midX, y: h - 12))
                }
            }
            for m in range where Piano.isBlack(m) {
                guard let leftWhite = whiteX[m - 1] else { continue }
                let bw = w * 0.6
                let rect = CGRect(x: leftWhite + w - bw / 2, y: 0, width: bw, height: h * 0.62)
                context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(fill(m, black: true)))
                if showNames, expected.contains(m) || correct.contains(m) || wrong.contains(m) {
                    context.draw(Text(Piano.name(m)).font(.system(size: min(11, bw * 0.4), weight: .semibold)).foregroundStyle(.white),
                                 at: CGPoint(x: rect.midX, y: rect.maxY - 10))
                }
            }
        }
    }
}
