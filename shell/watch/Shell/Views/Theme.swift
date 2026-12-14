import ShellCore
import SwiftUI
import UIKit
import WatchKit

enum HapticsBridge {
    static func click() { WKInterfaceDevice.current().play(.click) }
    static func start() { WKInterfaceDevice.current().play(.start) }
    static func stop() { WKInterfaceDevice.current().play(.stop) }
    static func warning() { WKInterfaceDevice.current().play(.notification) }
    static func success() { WKInterfaceDevice.current().play(.success) }
    static func failure() { WKInterfaceDevice.current().play(.failure) }
}

extension Color {
    init(hex: String, fallback: Color = .white) {
        if let (r, g, b) = rgb(fromHex: hex) {
            self = Color(red: r, green: g, blue: b)
        } else {
            self = fallback
        }
    }
}

/// The original shell mark: three stacked arcs over a ring. Replaceable by an
/// asset named "Agent-<id>" when artwork exists; never required to build.
struct AgentMark: View {
    let agent: AgentDTO?
    var size: CGFloat = 44

    var body: some View {
        let accent = Color(hex: agent?.accent ?? "#FFFFFF")
        ZStack {
            Circle().strokeBorder(accent, lineWidth: max(2, size / 14))
            if let id = agent?.id, let image = UIImage(named: "Agent-\(id)") {
                Image(uiImage: image).resizable().scaledToFit().clipShape(Circle()).padding(size / 10)
            } else {
                Text(agent?.initials ?? "?")
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)  // the name is always shown as text beside it
    }
}

struct ShellGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            for i in 0..<3 {
                let inset = CGFloat(i) * w * 0.14
                let rect = CGRect(x: inset, y: inset + h * 0.1, width: w - 2 * inset, height: h - 2 * inset)
                var p = Path()
                p.addArc(center: CGPoint(x: rect.midX, y: rect.maxY), radius: rect.width / 2,
                         startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                ctx.stroke(p, with: .color(.white.opacity(1 - Double(i) * 0.25)), lineWidth: 2)
            }
        }
        .frame(width: 18, height: 14)
        .accessibilityHidden(true)
    }
}

/// A persistent text label: never colour alone.
struct StatusTag: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(.caption2, design: .rounded).weight(.bold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(Capsule().stroke(.white.opacity(0.6), lineWidth: 1))
    }
}
