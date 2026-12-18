import PianoEar
import PianoLessons
import SwiftUI

/// The curtain-up card before a lesson: unit, title, what's coming.
struct LessonIntro: View {
    let lesson: Lesson
    let challenges: Int
    let go: () -> Void

    @State private var appeared = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let unit = Course.unit(containing: lesson.id)
        let colour = unit?.color ?? .blue
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            colour.opacity(0.25).ignoresSafeArea()
            HStack(spacing: 50) {
                Pip(mood: .talking, size: 260)
                    .scaleEffect(appeared ? 1 : 0.4)
                    .rotationEffect(.degrees(appeared ? 0 : -25))
                VStack(alignment: .leading, spacing: 14) {
                    if let unit {
                        Text("\(unit.stage.uppercased()) · UNIT \(unit.id) · \(lesson.lessonKind == .learn ? "NEW IDEA" : lesson.lessonKind == .practice ? "PRACTICE" : "SONG")")
                            .font(.subheadline.weight(.heavy))
                            .foregroundStyle(.secondary)
                        Text("UNIT \(unit.id) · \(unit.title.uppercased())")
                            .font(.headline.weight(.heavy))
                            .foregroundStyle(colour)
                    }
                    if Course.isBoss(lesson.id) {
                        Label("BOSS SONG · +\(XP.bossBonus) XP · opens the unit chest", systemImage: "crown.fill")
                            .font(.headline.weight(.heavy))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .glassCapsule(tint: .purple.opacity(0.5))
                            .symbolEffect(.bounce, options: .repeating.speed(0.5))
                    }
                    Text(lesson.title)
                        .font(.display(64))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(lesson.summary).font(.title2).foregroundStyle(.secondary)
                    if let hands = HandPosition.instruction(HandPosition.start(of: lesson)) {
                        HandsReadyCard(lesson: lesson, text: hands)
                    }
                    HStack(spacing: 14) {
                        chip("\(challenges) challenges", "square.stack.3d.up.fill")
                        // About 20 seconds a challenge, rounded to whole minutes.
                        chip("About \(max(1, Int((Double(challenges) * 20 / 60).rounded()))) min", "clock.fill")
                        if !lesson.events.isEmpty {
                            chip(lesson.hands == .both ? "Both hands" : (lesson.hands == .left ? "Left hand" : "Right hand"),
                                 "hand.raised.fill")
                        }
                    }
                    Button(action: go) {
                        Label("Let's go!", systemImage: "play.fill")
                            .font(.display(30))
                            .padding(.horizontal, 26).padding(.vertical, 6)
                    }
                    .glassButton(prominent: true, tint: .green)
                    .controlSize(.extraLarge)
                    .voiceButton("Let's go!", action: go)
                    .padding(.top, 12)
                }
                .offset(x: appeared ? 0 : 60)
                .opacity(appeared ? 1 : 0)
                .frame(maxWidth: 560, alignment: .leading)
            }
            .padding(56)
        }
        // The title bar is hidden behind this card, so it needs its own way out.
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.title2.bold()).padding(14)
            }
            .glassButton()
            .accessibilityLabel("Close")
            .padding(24)
        }
        .onAppear {
            withAnimation(.spring(duration: 0.7, bounce: 0.45)) { appeared = true }
        }
    }

    private func chip(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.headline)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .glassCapsule()
    }
}

/// "+10 XP" floating up from the middle of the screen to the counter.
struct FlyingXP: View {
    let amount: Int
    @State private var gone = false

    var body: some View {
        GeometryReader { geo in
            Label("+\(amount) XP", systemImage: "bolt.fill")
                .font(.display(44))
                .foregroundStyle(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom))
                .shadow(color: .orange.opacity(0.5), radius: 10)
                .scaleEffect(gone ? 0.5 : 1.15)
                .opacity(gone ? 0 : 1)
                .position(x: gone ? geo.size.width - 110 : geo.size.width * 0.55,
                          y: gone ? 30 : geo.size.height * 0.5)
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeIn(duration: 0.9).delay(0.35)) { gone = true }
        }
    }
}

/// Sparks bursting up from the keys that were just played right. Lines up
/// with `PianoKeyboardView` (same range, same key widths).
struct KeySparks: View {
    let range: ClosedRange<Int>
    let notes: Set<Int>
    let trigger: Int
    @State private var start: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: start == nil)) { context in
            Canvas { gc, size in
                guard let start else { return }
                let t = context.date.timeIntervalSince(start)
                guard t < 0.9 else { return }
                let whites = range.filter { !Piano.isBlack($0) }
                guard !whites.isEmpty else { return }
                let w = size.width / CGFloat(whites.count)
                for note in notes {
                    // Centre of the key: white keys by index; black keys sit on
                    // the line after the white key below them.
                    let x: CGFloat
                    if let i = whites.firstIndex(of: note) {
                        x = (CGFloat(i) + 0.5) * w
                    } else if let i = whites.firstIndex(of: note - 1) {
                        x = CGFloat(i + 1) * w
                    } else { continue }
                    let y = size.height * 0.75
                    for k in 0..<14 {
                        let angle = -Double.pi / 2 + (Double(k) - 6.5) * 0.17
                        let speed = 220 + Double((k * 37 + note * 13) % 90)
                        let px = x + CGFloat(cos(angle) * speed * t)
                        let py = y + CGFloat(sin(angle) * speed * t + 300 * t * t)
                        let r = CGFloat(5 * (1 - t))
                        var g = gc
                        g.opacity = max(0, 1 - t / 0.9)
                        let colour: Color = k.isMultiple(of: 3) ? .white : (k.isMultiple(of: 2) ? .yellow : .green)
                        g.fill(Path(ellipseIn: CGRect(x: px - r, y: py - r, width: 2 * r, height: 2 * r)), with: .color(colour))
                    }
                    // A glow ring on the key itself.
                    var ring = gc
                    ring.opacity = max(0, 0.8 - t)
                    let rr = CGFloat(18 + 60 * t)
                    ring.stroke(Path(ellipseIn: CGRect(x: x - rr, y: y - rr, width: 2 * rr, height: 2 * rr)),
                                with: .color(.green), lineWidth: 4)
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) {
            guard !reduceMotion, !notes.isEmpty else { return }
            start = Date()
            Task {
                try? await Task.sleep(for: .seconds(1))
                start = nil
            }
        }
    }
}

/// A treasure chest for finishing a unit: tap it to open.
struct TreasureChest: View {
    let unit: Int
    let open: () -> Void
    @State private var opened = false
    @State private var wobble = false

    var body: some View {
        Button {
            guard !opened else { return }
            withAnimation(.spring(duration: 0.6, bounce: 0.5)) { opened = true }
            open()
        } label: {
            HStack(spacing: 22) {
                chest
                VStack(alignment: .leading, spacing: 4) {
                    Text(opened ? "+\(Treasure.chestXP) XP!" : "Unit \(unit) complete!")
                        .font(.display(30))
                    Text(opened ? "Treasure for finishing the unit." : "Tap the chest to open it.")
                        .font(.headline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .glassPanel(cornerRadius: 26, tint: .yellow.opacity(0.5), interactive: !opened)
        }
        .buttonStyle(PressScale())
        .overlay { if opened { ConfettiBurst(trigger: 1, colours: [.yellow, .orange, .white]) } }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.18).repeatForever(autoreverses: true)) { wobble = true }
        }
    }

    private var chest: some View {
        let wood = Color(red: 0.62, green: 0.36, blue: 0.16)
        return ZStack(alignment: .top) {
            // Box.
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [wood, wood.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                .frame(width: 84, height: 50)
                .overlay(Rectangle().fill(.yellow).frame(width: 84, height: 6))
                .overlay(RoundedRectangle(cornerRadius: 3).fill(.yellow).frame(width: 14, height: 18))
                .offset(y: 30)
            // Glow when open.
            if opened {
                Circle().fill(RadialGradient(colors: [.yellow, .clear], center: .center, startRadius: 0, endRadius: 50))
                    .frame(width: 100, height: 100)
                    .offset(y: -10)
                Image(systemName: "bolt.fill").font(.system(size: 30)).foregroundStyle(.yellow).offset(y: 8)
            }
            // Lid.
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [wood.opacity(0.9), wood], startPoint: .top, endPoint: .bottom))
                .frame(width: 88, height: 32)
                .overlay(Rectangle().fill(.yellow).frame(width: 10, height: 32))
                .rotationEffect(.degrees(opened ? -38 : (wobble ? -3 : 3)), anchor: .bottomLeading)
                .offset(y: opened ? -6 : 2)
        }
        .frame(width: 100, height: 86)
    }
}

/// "New for Pip!" with a preview and a button to put it on.
struct NewItemBanner: View {
    let item: WardrobeItem
    @Environment(PlayerState.self) private var player

    var body: some View {
        let wearing = player.outfit[item.slot] == item.id
        HStack(spacing: 18) {
            Pip(mood: .cheering, size: 70, outfit: preview)
            VStack(alignment: .leading, spacing: 2) {
                Text("New for \(player.buddy.name)!").font(.caption.weight(.heavy)).foregroundStyle(.pink)
                Text(item.name).font(.display(26))
            }
            Spacer(minLength: 0)
            Button(wearing ? "Wearing it" : "Put it on", systemImage: wearing ? "checkmark" : "tshirt.fill") {
                withAnimation(.bouncy) { player.outfit[item.slot] = item.id }
            }
            .glassButton(prominent: !wearing, tint: .pink)
            .disabled(wearing)
        }
        .padding(14)
        .glassPanel(cornerRadius: 24, tint: .pink.opacity(0.25))
    }

    private var preview: PipOutfit {
        var o = player.outfit
        o[item.slot] = item.id
        return o
    }
}


/// "Hands ready": where each hand starts, in words and on a little
/// keyboard with finger numbers.
struct HandsReadyCard: View {
    let lesson: Lesson
    let text: String

    var body: some View {
        let start = HandPosition.start(of: lesson)
        var fingers: [Int: Int] = [:]
        for h in start { for (i, k) in h.keys.enumerated() { fingers[k] = i + 1 } }
        let keys = start.flatMap(\.keys)
        var lo = (keys.min() ?? 60) - 2, hi = (keys.max() ?? 67) + 2
        if hi - lo < 14 { lo -= (14 - (hi - lo)) / 2; hi = lo + 14 }
        while Piano.isBlack(lo) { lo -= 1 }
        while Piano.isBlack(hi) { hi += 1 }
        return VStack(alignment: .leading, spacing: 10) {
            Label("Hands ready", systemImage: "hand.raised.fingers.spread.fill")
                .font(.headline.weight(.heavy))
                .foregroundStyle(.purple)
            Text(text).font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            PianoKeyboardView(range: lo...hi, showNames: true, fingers: fingers)
                .frame(height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .glassPanel(cornerRadius: 22, tint: .purple.opacity(0.15))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hands ready. \(text)")
    }
}
