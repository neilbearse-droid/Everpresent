import PianoLessons
import SwiftUI

/// The mock-recital audience: Pip, Roo and Clyde in the front row of a
/// little theatre. They watch quietly while the kid plays (so the ear can
/// listen), sway a little when the music goes well, then jump up and cheer.
struct AudienceRow: View {
    enum Phase: Equatable { case waiting, listening, finale }

    var phase: Phase
    /// Goes up with each note played on time: the audience perks up.
    var excitement = 0
    var size: CGFloat = 92

    @Environment(PlayerState.self) private var player
    @State private var perk: Buddy?
    @State private var bubbles = false

    /// The player's own teacher sits in the middle seat.
    private var seats: [Buddy] {
        let mine = player.buddy
        let others = Buddy.allCases.filter { $0 != mine }
        return [others[0], mine, others[1]]
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // A soft spotlight on the stage floor.
            Ellipse()
                .fill(RadialGradient(colors: [.yellow.opacity(0.28), .clear], center: .center, startRadius: 4, endRadius: size * 2.6))
                .frame(width: size * 5.2, height: size * 0.9)
                .offset(y: size * 0.18)
            HStack(alignment: .bottom, spacing: size * 0.35) {
                ForEach(seats) { buddy in seat(buddy) }
            }
        }
        .frame(height: size * (phase == .finale ? 2.1 : 1.45), alignment: .bottom)
        .onChange(of: excitement) { _, n in
            // Every few good notes, one of them sways along.
            guard phase == .listening, n > 0, n % 4 == 0 else { return }
            let who = seats[(n / 4) % 3]
            withAnimation(.spring(duration: 0.35, bounce: 0.5)) { perk = who }
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                withAnimation(.smooth) { if perk == who { perk = nil } }
            }
        }
        .onChange(of: phase) { _, p in
            withAnimation(.spring(duration: 0.5, bounce: 0.45).delay(0.15)) { bubbles = p == .finale }
        }
        .onAppear { bubbles = phase == .finale }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phase == .finale ? "Pip, Roo and Clyde are cheering" : "Pip, Roo and Clyde are in the audience")
    }

    private func seat(_ buddy: Buddy) -> some View {
        let mine = buddy == player.buddy
        let mood: Pip.Mood = switch phase {
        case .waiting: .idle
        case .listening: perk == buddy ? .dancing : .listening
        case .finale: .cheering
        }
        return VStack(spacing: 4) {
            if phase == .finale && bubbles {
                Text(Self.shout(buddy))
                    .font(.system(size: size * 0.19, weight: .heavy, design: .rounded))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.white, in: Capsule())
                    .foregroundStyle(.black)
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                    .transition(.scale(scale: 0.3, anchor: .bottom).combined(with: .opacity))
            }
            ZStack(alignment: .bottom) {
                // A red velvet theatre seat behind each of them.
                RoundedRectangle(cornerRadius: size * 0.14)
                    .fill(LinearGradient(colors: [Color(red: 0.72, green: 0.1, blue: 0.16), Color(red: 0.45, green: 0.04, blue: 0.1)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: size * 0.95, height: size * 0.62)
                    .offset(y: phase == .finale ? size * 0.05 : 0)
                Pip(mood: mood, size: size * (mine ? 1.08 : 1), outfit: mine ? nil : PipOutfit(), buddy: buddy)
                    // They stand up for the finale.
                    .offset(y: phase == .finale ? -size * 0.38 : -size * 0.12)
                    .scaleEffect(perk == buddy ? 1.08 : 1, anchor: .bottom)
            }
        }
    }

    private static func shout(_ buddy: Buddy) -> String {
        switch buddy {
        case .pip: "Bravo! 🎉"
        case .roo: "Encore! 👏"
        case .clyde: "WOOO! 🙌"
        }
    }
}

/// A short burst of applause from a small, very enthusiastic crowd:
/// claps from three pairs of paws, a whistle, then a fade.
enum Applause {
    static func render(sampleRate: Double, seconds: Double = 3.6) -> [Float] {
        let count = Int(sampleRate * seconds)
        var out = [Float](repeating: 0, count: count)
        var rng = SystemRandomNumberGenerator()
        func noise() -> Float { Float.random(in: -1...1, using: &rng) }
        // Clappers, each with their own speed and loudness.
        for clapper in 0..<7 {
            let rate = Double.random(in: 4.2...6.4, using: &rng)
            var t = Double.random(in: 0...0.2, using: &rng)
            let loud = Float(clapper < 3 ? 0.32 : 0.16)
            let tone = Float.random(in: 0.25...0.6, using: &rng)   // brighter or duller hands
            while t < seconds - 0.05 {
                let start = Int(t * sampleRate)
                let length = Int(sampleRate * 0.018)
                var low: Float = 0
                for i in 0..<length where start + i < count {
                    let n = noise()
                    low += tone * (n - low)                           // a little low-pass
                    let env = expf(-Float(i) / Float(length) * 5)
                    out[start + i] += (n - low) * env * loud
                }
                t += 1 / rate * Double.random(in: 0.82...1.18, using: &rng)
            }
        }
        // One cheerful whistle, rising.
        let ws = Int(sampleRate * 0.5), wl = Int(sampleRate * 0.6)
        var phase = 0.0
        for i in 0..<wl where ws + i < count {
            let f = 1900 + 700 * Double(i) / Double(wl)
            phase += 2 * .pi * f / sampleRate
            let env = Float(sin(.pi * Double(i) / Double(wl)))
            out[ws + i] += Float(sin(phase)) * env * 0.12
        }
        // Swell in, fade out, keep it gentle.
        let fadeIn = Int(sampleRate * 0.25), fadeOut = Int(sampleRate * 1.4)
        for i in 0..<count {
            var g: Float = 1
            if i < fadeIn { g = Float(i) / Float(fadeIn) }
            if i > count - fadeOut { g = min(g, Float(count - i) / Float(fadeOut)) }
            out[i] = max(-0.9, min(0.9, out[i] * g * 0.8))
        }
        return out
    }
}
