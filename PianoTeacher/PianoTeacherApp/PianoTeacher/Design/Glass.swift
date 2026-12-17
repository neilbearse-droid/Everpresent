import SwiftUI

// MARK: - Liquid Glass, with a fallback
//
// Built with Xcode 26 and running on iPadOS 26, these use Apple's Liquid
// Glass (`glassEffect`, `GlassEffectContainer`, the glass button styles).
// Older SDKs or systems get frosted material with a light rim, so the app
// still builds and looks right everywhere. `#if compiler(>=6.2)` keeps the
// iOS 26 calls away from older compilers (Xcode 16).

extension View {
    /// A glass panel in the given shape, optionally tinted. `interactive`
    /// makes it react to touch (for tappable cards).
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat = 28, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base: Glass = tint.map { Glass.regular.tint($0.opacity(0.55)) } ?? .regular
            self.glassEffect(interactive ? base.interactive() : base, in: .rect(cornerRadius: cornerRadius))
        } else {
            self.modifier(FrostedPanel(cornerRadius: cornerRadius, tint: tint))
        }
        #else
        self.modifier(FrostedPanel(cornerRadius: cornerRadius, tint: tint))
        #endif
    }

    /// A glass capsule (pills, chips, feedback bubbles).
    @ViewBuilder
    func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base: Glass = tint.map { Glass.regular.tint($0.opacity(0.6)) } ?? .regular
            self.glassEffect(interactive ? base.interactive() : base, in: .capsule)
        } else {
            self.modifier(FrostedCapsule(tint: tint))
        }
        #else
        self.modifier(FrostedCapsule(tint: tint))
        #endif
    }

    /// Glass button style; `prominent` for the one main action on a screen.
    @ViewBuilder
    func glassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent).tint(tint) } else { self.buttonStyle(.glass).tint(tint) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent).tint(tint) } else { self.buttonStyle(.bordered).tint(tint) }
        }
        #else
        if prominent { self.buttonStyle(.borderedProminent).tint(tint) } else { self.buttonStyle(.bordered).tint(tint) }
        #endif
    }
}

/// Groups glass shapes so they blend and morph into each other (iOS 26).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Pre-iOS 26 look: thin material, a bright top rim and a soft shadow.
private struct FrostedPanel: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape.fill(.ultraThinMaterial)
                if let tint { shape.fill(tint.opacity(0.28)) }
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
            }
            .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
    }
}

private struct FrostedCapsule: ViewModifier {
    let tint: Color?

    func body(content: Content) -> some View {
        content
            .background {
                Capsule().fill(.ultraThinMaterial)
                if let tint { Capsule().fill(tint.opacity(0.3)) }
            }
            .overlay { Capsule().strokeBorder(.white.opacity(0.55), lineWidth: 1) }
            .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
    }
}

// MARK: - Background

/// A slowly drifting mesh gradient behind every screen, tinted with the
/// player's colour, so the glass always has something lovely to refract.
struct AuroraBackground: View {
    var tint: Color = .blue
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            MeshGradient(width: 3, height: 3, points: Self.points(at: t), colors: palette)
            .ignoresSafeArea()
        }
    }

    /// The middle points drift on slow sine waves; the corners stay put.
    static func points(at t: Double) -> [SIMD2<Float>] {
        func w(_ phase: Double, _ amount: Double) -> Float { Float(0.5 + amount * sin(t * 0.18 + phase)) }
        return [
            SIMD2(0, 0), SIMD2(w(0, 0.2), 0), SIMD2(1, 0),
            SIMD2(0, w(1.3, 0.18)), SIMD2(w(2.1, 0.15), w(0.7, 0.15)), SIMD2(1, w(2.9, 0.18)),
            SIMD2(0, 1), SIMD2(w(4.0, 0.2), 1), SIMD2(1, 1),
        ]
    }

    private var palette: [Color] {
        let dark = scheme == .dark
        let base: Color = dark ? Color(white: 0.06) : Color(white: 0.97)
        let soft = tint.opacity(dark ? 0.45 : 0.30)
        let warm = Color.orange.opacity(dark ? 0.25 : 0.18)
        let cool = Color.indigo.opacity(dark ? 0.40 : 0.20)
        let mint = Color.mint.opacity(dark ? 0.25 : 0.20)
        return [
            soft, base, cool,
            base, tint.opacity(dark ? 0.25 : 0.12), warm,
            mint, base, soft,
        ]
    }
}

/// Puts the aurora behind a screen and keeps navigation bars clear.
struct ScreenBackground: ViewModifier {
    var tint: Color
    /// The title bar's own background: hidden over most screens; visible
    /// where content scrolls underneath it.
    var bar: Visibility = .hidden
    func body(content: Content) -> some View {
        content
            // Fill the whole screen, so the colour never stops short of the edges.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { AuroraBackground(tint: tint).ignoresSafeArea() }
            .toolbarBackground(bar, for: .navigationBar)
    }
}

extension View {
    func screenBackground(_ tint: Color = .blue, bar: Visibility = .hidden) -> some View {
        modifier(ScreenBackground(tint: tint, bar: bar))
    }
}

// MARK: - Type

extension Font {
    /// Big rounded display type for titles and feedback.
    static func display(_ size: CGFloat, weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

// MARK: - Celebration

/// A burst of confetti, drawn once when `trigger` changes. Calm, short and
/// skipped entirely with Reduce Motion.
struct ConfettiBurst: View {
    var trigger: Int
    var colours: [Color] = [.pink, .orange, .yellow, .green, .mint, .blue, .purple]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?

    private struct Piece {
        let angle: Double, speed: Double, spin: Double, size: CGFloat, colour: Int, delay: Double
    }

    @State private var pieces: [Piece] = []

    var body: some View {
        TimelineView(.animation(paused: start == nil)) { context in
            Canvas { gc, size in
                guard let start else { return }
                let t = context.date.timeIntervalSince(start)
                let origin = CGPoint(x: size.width / 2, y: size.height * 0.35)
                for p in pieces {
                    let tt = t - p.delay
                    guard tt > 0, tt < 2.4 else { continue }
                    let x = origin.x + cos(p.angle) * p.speed * tt
                    let y = origin.y + sin(p.angle) * p.speed * tt + 420 * tt * tt
                    var g = gc
                    g.opacity = max(0, 1 - tt / 2.4)
                    g.translateBy(x: x, y: y)
                    g.rotate(by: .radians(p.spin * tt))
                    g.fill(Path(roundedRect: CGRect(x: -p.size / 2, y: -p.size / 4, width: p.size, height: p.size / 2), cornerRadius: 2),
                           with: .color(colours[p.colour % colours.count]))
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear { if trigger > 0 { fire() } }
        .onChange(of: trigger) { if trigger > 0 { fire() } }
    }

    private func fire() {
        guard !reduceMotion else { return }
        pieces = (0..<90).map { _ in
            Piece(angle: .random(in: -.pi ... 0), speed: .random(in: 260...720), spin: .random(in: -9...9),
                  size: .random(in: 8...16), colour: .random(in: 0..<100), delay: .random(in: 0...0.15))
        }
        start = Date()
        Task {
            try? await Task.sleep(for: .seconds(2.6))
            start = nil
        }
    }
}

// MARK: - Shared lesson pieces

extension View {
    /// The score's "paper": a bright glass sheet, so notation stays crisp.
    func scorePaper() -> some View {
        self.padding(.horizontal, 14).padding(.vertical, 10)
            .glassPanel(cornerRadius: 34, tint: Color(uiColor: .systemBackground).opacity(0.7))
    }

    /// A glass tray for the on-screen keyboard.
    func keyboardTray() -> some View {
        self.padding(12).glassPanel(cornerRadius: 26)
    }
}

/// A big rounded message in a tinted glass capsule that pops when it changes.
struct FeedbackPill: View {
    let text: String
    var tint: Color? = nil
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let symbol { Image(systemName: symbol).symbolEffect(.bounce, value: text) }
            Text(text)
        }
        .font(.display(30, weight: .bold))
        .padding(.horizontal, 28).padding(.vertical, 12)
        .glassCapsule(tint: tint)
        .contentTransition(.interpolate)
        .animation(.spring(duration: 0.35, bounce: 0.35), value: text)
        .id(tint?.description ?? "plain")
    }
}

/// A slim progress track inside a glass capsule.
struct GlassProgress: View {
    let value: Double
    var tint: Color = .green
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 14) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.08))
                    Capsule().fill(tint.gradient)
                        .frame(width: max(12, geo.size.width * min(1, max(0, value))))
                        .shadow(color: tint.opacity(0.5), radius: 6)
                }
            }
            .frame(height: 12)
            if let trailing {
                Text(trailing).font(.headline.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .glassCapsule()
        .animation(.spring(duration: 0.5), value: value)
    }
}
