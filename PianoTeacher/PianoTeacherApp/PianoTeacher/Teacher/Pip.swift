import PianoLessons
import SwiftUI

/// The teacher, drawn entirely in SwiftUI shapes (no artwork to license).
/// Each kid picks one of three buddies (see `Buddy`): Pip the songbird, Roo
/// the kangaroo or Clyde the yeti. All three bob and blink while idle, talk,
/// tilt their head to listen, and bounce with their arms up when the kids
/// get it right. The view is still called `Pip` because Pip came first.
struct Pip: View {
    enum Mood: Equatable {
        case idle, talking, listening, cheering, oops, thinking
        /// Bopping along while Pip plays a demo.
        case dancing
    }

    var mood: Mood = .idle
    var size: CGFloat = 160
    /// What to wear. nil: the current player's outfit.
    var outfit: PipOutfit? = nil
    /// Who to draw. nil: the current player's buddy.
    var buddy: Buddy? = nil

    @Environment(PlayerState.self) private var player: PlayerState?

    private var who: Buddy { buddy ?? player?.buddy ?? .pip }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            // Keep the clock small so sin() stays precise in CGFloat.
            let t = CGFloat(timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
            bird(t: reduceMotion ? 0 : t)
        }
        .frame(width: size, height: size * 1.05)
        .accessibilityElement()
        .accessibilityLabel("\(who.name) the teacher")
    }

    private func bird(t: CGFloat) -> some View {
        let s = size
        // Motion per mood.
        let bob: CGFloat = switch mood {
        case .cheering: -abs(sin(t * 7)) * 0.16
        case .dancing: -abs(sin(t * 6.3)) * 0.08
        case .talking: sin(t * 9) * 0.012
        case .oops: 0
        default: sin(t * 2.2) * 0.02
        }
        let tilt: CGFloat = switch mood {
        case .listening: -14 + sin(t * 1.6) * 3
        case .oops: 10
        case .thinking: 8 + sin(t * 1.2) * 2
        case .dancing: sin(t * 3.15) * 12
        default: sin(t * 1.3) * 2
        }
        // Blink for a tenth of a second every few seconds.
        let blinkPhase = t.truncatingRemainder(dividingBy: 3.7)
        let eyeOpen: CGFloat = mood == .cheering ? 0.25 : (blinkPhase < 0.12 ? 0.1 : (mood == .oops ? 0.6 : 1))
        let beakOpen: CGFloat = switch mood {
        case .talking: max(0, sin(t * 14)) * 0.7
        case .cheering: 0.8
        case .dancing: 0.3 + max(0, sin(t * 6.3)) * 0.4
        case .oops: 0.25
        default: 0
        }
        let wingLift: CGFloat = switch mood {
        case .cheering: 35 + sin(t * 14) * 20
        case .dancing: 18 + sin(t * 6.3) * 16
        default: sin(t * 2.2) * 3
        }

        let pose = Pose(s: s, eyeOpen: eyeOpen, mouthOpen: beakOpen, armLift: wingLift)
        return ZStack {
            // Shadow on the ground.
            Ellipse()
                .fill(.black.opacity(0.12 - bob * 0.4))
                .frame(width: s * (0.55 + bob), height: s * 0.07)
                .offset(y: s * 0.48)
                .blur(radius: 3)

            ZStack {
                switch who {
                case .pip: songbird(pose)
                case .roo: kangaroo(pose, t: t)
                case .clyde: yeti(pose)
                }

                PipOutfitView(outfit: outfit ?? player?.outfit ?? PipOutfit(), s: s)

                // A tiny music note while thinking or talking.
                if mood == .thinking || mood == .listening {
                    Image(systemName: mood == .listening ? "ear.fill" : "music.note")
                        .font(.system(size: s * 0.16, weight: .bold))
                        .foregroundStyle(who == .pip ? Pip.orange : (who == .roo ? Roo.fur : Clyde.face))
                        .offset(x: s * 0.46, y: -s * 0.42 + sin(t * 3) * s * 0.03)
                        .opacity(0.85)
                }
            }
            .rotationEffect(.degrees(Double(tilt)))
            .offset(y: s * bob)

            if mood == .cheering || mood == .dancing {
                sparkles(s, t: t)
            }
        }
        .animation(.spring(duration: 0.3), value: mood)
    }

    /// Sizes and live motion shared by all three characters.
    struct Pose {
        let s: CGFloat
        let eyeOpen: CGFloat
        let mouthOpen: CGFloat
        let armLift: CGFloat
    }

    // MARK: Pip, the songbird

    @ViewBuilder private func songbird(_ p: Pose) -> some View {
        let s = p.s
                // Feet.
                HStack(spacing: s * 0.14) {
                    foot(s); foot(s)
                }
                .offset(y: s * 0.40)

                // Tail.
                Capsule()
                    .fill(Pip.orange.gradient)
                    .frame(width: s * 0.14, height: s * 0.34)
                    .rotationEffect(.degrees(-55))
                    .offset(x: -s * 0.42, y: s * 0.12)

                // Body.
                Circle()
                    .fill(RadialGradient(colors: [Pip.light, Pip.yellow, Pip.orange],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: s * 0.62))
                    .frame(width: s * 0.86, height: s * 0.86)
                    .shadow(color: Pip.orange.opacity(0.35), radius: 10, y: 6)

                // Belly.
                Ellipse()
                    .fill(Pip.cream.opacity(0.9))
                    .frame(width: s * 0.5, height: s * 0.4)
                    .offset(y: s * 0.2)

                // Wings.
                wing(s).rotationEffect(.degrees(Double(-p.armLift)), anchor: .topTrailing)
                    .offset(x: -s * 0.38, y: s * 0.06)
                wing(s).scaleEffect(x: -1).rotationEffect(.degrees(Double(p.armLift)), anchor: .topLeading)
                    .offset(x: s * 0.38, y: s * 0.06)

                // Head tuft: three little feathers.
                ForEach(0..<3) { i in
                    Capsule()
                        .fill(Pip.orange)
                        .frame(width: s * 0.05, height: s * 0.16)
                        .rotationEffect(.degrees(Double(i - 1) * 24))
                        .offset(x: CGFloat(i - 1) * s * 0.05, y: -s * 0.45)
                }

                // Face.
                ZStack {
                    HStack(spacing: s * 0.13) {
                        eye(s, open: p.eyeOpen)
                        eye(s, open: p.eyeOpen)
                    }
                    .offset(y: -s * 0.1)
                    // Cheeks.
                    HStack(spacing: s * 0.34) {
                        Circle().fill(Color.pink.opacity(0.35)).frame(width: s * 0.1)
                        Circle().fill(Color.pink.opacity(0.35)).frame(width: s * 0.1)
                    }
                    .offset(y: s * 0.02)
                    beak(s, open: p.mouthOpen).offset(y: s * 0.02)
                }

    }

    // MARK: Roo, the kangaroo

    @ViewBuilder private func kangaroo(_ p: Pose, t: CGFloat) -> some View {
        let s = p.s
        // Big feet.
        HStack(spacing: s * 0.06) {
            Capsule().fill(Roo.dark).frame(width: s * 0.26, height: s * 0.08)
            Capsule().fill(Roo.dark).frame(width: s * 0.26, height: s * 0.08)
        }
        .offset(y: s * 0.43)
        // Thick tail, curling to the ground behind.
        Capsule()
            .fill(LinearGradient(colors: [Roo.fur, Roo.dark], startPoint: .top, endPoint: .bottom))
            .frame(width: s * 0.13, height: s * 0.5)
            .rotationEffect(.degrees(-62))
            .offset(x: -s * 0.42, y: s * 0.3)
        // Ears: long, with pink insides, twitching now and then.
        let twitch: CGFloat = max(0, sin(t * 1.7)) > 0.97 ? 8 : 0
        ForEach(0..<2) { i in
            let side: CGFloat = i == 0 ? -1 : 1
            ZStack {
                Ellipse().fill(Roo.fur).frame(width: s * 0.15, height: s * 0.36)
                Ellipse().fill(Roo.ear).frame(width: s * 0.07, height: s * 0.24).offset(y: s * 0.02)
            }
            .rotationEffect(.degrees(Double(side * (18 + twitch))), anchor: .bottom)
            .offset(x: side * s * 0.17, y: -s * 0.5)
        }
        // Body: a tall pear.
        Ellipse()
            .fill(RadialGradient(colors: [Roo.light, Roo.fur, Roo.dark],
                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: s * 0.6))
            .frame(width: s * 0.78, height: s * 0.9)
            .shadow(color: Roo.dark.opacity(0.35), radius: 10, y: 6)
        // Belly and pouch, with a note peeking out.
        Ellipse().fill(Roo.belly).frame(width: s * 0.46, height: s * 0.42).offset(y: s * 0.2)
        Image(systemName: "music.note")
            .font(.system(size: s * 0.11, weight: .black))
            .foregroundStyle(Pip.orange)
            .offset(x: s * 0.05, y: s * 0.2 + sin(t * 2.4) * s * 0.015)
        Capsule()
            .fill(Roo.fur.opacity(0.9))
            .frame(width: s * 0.38, height: s * 0.05)
            .offset(y: s * 0.26)
        // Little arms.
        Capsule().fill(Roo.fur).frame(width: s * 0.09, height: s * 0.24)
            .rotationEffect(.degrees(Double(25 - p.armLift)), anchor: .top)
            .offset(x: -s * 0.3, y: s * 0.06)
        Capsule().fill(Roo.fur).frame(width: s * 0.09, height: s * 0.24)
            .rotationEffect(.degrees(Double(-25 + p.armLift)), anchor: .top)
            .offset(x: s * 0.3, y: s * 0.06)
        // Face: eyes, a long snout, a dark nose and a mouth.
        ZStack {
            HStack(spacing: s * 0.12) {
                eye(s, open: p.eyeOpen); eye(s, open: p.eyeOpen)
            }
            .offset(y: -s * 0.15)
            Ellipse().fill(Roo.belly).frame(width: s * 0.26, height: s * 0.17).offset(y: s * 0.0)
            Ellipse().fill(Color(white: 0.15)).frame(width: s * 0.09, height: s * 0.055).offset(y: -s * 0.045)
            Capsule().fill(Color(white: 0.2))
                .frame(width: s * 0.09, height: max(s * 0.012, s * 0.07 * p.mouthOpen))
                .offset(y: s * 0.035)
            HStack(spacing: s * 0.38) {
                Circle().fill(Color.pink.opacity(0.3)).frame(width: s * 0.08)
                Circle().fill(Color.pink.opacity(0.3)).frame(width: s * 0.08)
            }
            .offset(y: -s * 0.03)
        }
    }

    // MARK: Clyde, the yeti

    @ViewBuilder private func yeti(_ p: Pose) -> some View {
        let s = p.s
        // Big furry feet.
        HStack(spacing: s * 0.12) {
            Ellipse().fill(Clyde.face).frame(width: s * 0.22, height: s * 0.1)
            Ellipse().fill(Clyde.face).frame(width: s * 0.22, height: s * 0.1)
        }
        .offset(y: s * 0.43)
        // Small horns.
        ForEach(0..<2) { i in
            let side: CGFloat = i == 0 ? -1 : 1
            Triangle().fill(Clyde.horn)
                .frame(width: s * 0.1, height: s * 0.15)
                .rotationEffect(.degrees(Double(side * 22)))
                .offset(x: side * s * 0.24, y: -s * 0.42)
        }
        // Long shaggy arms.
        fluffyArm(s).rotationEffect(.degrees(Double(-p.armLift)), anchor: .topTrailing)
            .offset(x: -s * 0.42, y: s * 0.08)
        fluffyArm(s).scaleEffect(x: -1).rotationEffect(.degrees(Double(p.armLift)), anchor: .topLeading)
            .offset(x: s * 0.42, y: s * 0.08)
        // Shaggy body: a big snowball with tufts round the edge.
        ZStack {
            ForEach(0..<14) { i in
                let a = Double(i) / 14 * 2 * Double.pi
                Circle().fill(Clyde.shade)
                    .frame(width: s * 0.2)
                    .offset(x: CGFloat(cos(a)) * s * 0.41, y: CGFloat(sin(a)) * s * 0.43)
            }
            Ellipse()
                .fill(RadialGradient(colors: [.white, Clyde.fur, Clyde.shade],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: s * 0.6))
                .frame(width: s * 0.88, height: s * 0.92)
        }
        .shadow(color: Clyde.face.opacity(0.35), radius: 10, y: 6)
        // Face patch, eyes, and a wide friendly mouth with two teeth.
        ZStack {
            Ellipse().fill(Clyde.face).frame(width: s * 0.5, height: s * 0.38)
            HStack(spacing: s * 0.1) {
                eye(s, open: p.eyeOpen); eye(s, open: p.eyeOpen)
            }
            .offset(y: -s * 0.05)
            ZStack(alignment: .top) {
                Capsule().fill(Color(red: 0.2, green: 0.15, blue: 0.3))
                    .frame(width: s * 0.2, height: max(s * 0.03, s * 0.12 * p.mouthOpen))
                HStack(spacing: s * 0.04) {
                    Rectangle().fill(.white).frame(width: s * 0.035, height: s * 0.03)
                    Rectangle().fill(.white).frame(width: s * 0.035, height: s * 0.03)
                }
            }
            .offset(y: s * 0.09)
            HStack(spacing: s * 0.3) {
                Circle().fill(Color.pink.opacity(0.35)).frame(width: s * 0.07)
                Circle().fill(Color.pink.opacity(0.35)).frame(width: s * 0.07)
            }
            .offset(y: s * 0.05)
        }
        .offset(y: -s * 0.12)
    }

    private func fluffyArm(_ s: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            Capsule().fill(LinearGradient(colors: [Clyde.fur, Clyde.shade], startPoint: .top, endPoint: .bottom))
                .frame(width: s * 0.17, height: s * 0.4)
            Ellipse().fill(Clyde.face).frame(width: s * 0.13, height: s * 0.08).offset(y: -s * 0.01)
        }
        .rotationEffect(.degrees(16))
    }

    private func eye(_ s: CGFloat, open: CGFloat) -> some View {
        ZStack {
            Ellipse().fill(.white).frame(width: s * 0.17, height: s * 0.19)
            Circle().fill(Color(white: 0.12)).frame(width: s * 0.1).offset(x: s * 0.012, y: s * 0.01)
            Circle().fill(.white).frame(width: s * 0.035).offset(x: s * 0.035, y: -s * 0.02)
        }
        .scaleEffect(x: 1, y: max(0.08, open))
    }

    private func beak(_ s: CGFloat, open: CGFloat) -> some View {
        ZStack {
            Triangle().fill(Pip.beak)
                .frame(width: s * 0.14, height: s * 0.07)
                .rotationEffect(.degrees(180))
                .offset(y: -s * 0.01 - open * s * 0.02)
            Triangle().fill(Pip.beak.opacity(0.85))
                .frame(width: s * 0.11, height: s * 0.05 * (0.4 + open))
                .offset(y: s * 0.045 + open * s * 0.015)
        }
    }

    private func wing(_ s: CGFloat) -> some View {
        Ellipse()
            .fill(LinearGradient(colors: [Pip.orange, Pip.yellow], startPoint: .bottom, endPoint: .top))
            .frame(width: s * 0.2, height: s * 0.34)
            .rotationEffect(.degrees(20))
    }

    private func foot(_ s: CGFloat) -> some View {
        Capsule().fill(Pip.beak).frame(width: s * 0.12, height: s * 0.05)
    }

    private func sparkles(_ s: CGFloat, t: CGFloat) -> some View {
        ZStack {
            ForEach(0..<6) { i in sparkle(i, s: s, t: t) }
        }
    }

    private func sparkle(_ i: Int, s: CGFloat, t: CGFloat) -> some View {
        let even = i.isMultiple(of: 2)
        let angle: CGFloat = CGFloat(i) / 6 * 2 * CGFloat.pi + t * 0.8
        let x: CGFloat = cos(angle) * s * 0.62
        let y: CGFloat = sin(angle) * s * 0.55
        let glow: CGFloat = sin(t * 5 + CGFloat(i))
        let fade: Double = Double(0.6 + 0.4 * glow)
        let colour: Color = even ? Color.yellow : Pip.orange
        return Image(systemName: even ? "sparkle" : "music.note")
            .font(.system(size: s * 0.12, weight: .bold))
            .foregroundStyle(colour)
            .offset(x: x, y: y)
            .opacity(fade)
    }

    static let yellow = Color(red: 1.0, green: 0.80, blue: 0.25)
    static let light = Color(red: 1.0, green: 0.93, blue: 0.6)
    static let orange = Color(red: 0.98, green: 0.55, blue: 0.18)
    static let cream = Color(red: 1.0, green: 0.97, blue: 0.86)
    static let beak = Color(red: 0.95, green: 0.42, blue: 0.2)
}

/// Roo's colours.
enum Roo {
    static let fur = Color(red: 0.80, green: 0.52, blue: 0.30)
    static let light = Color(red: 0.93, green: 0.72, blue: 0.48)
    static let dark = Color(red: 0.58, green: 0.35, blue: 0.20)
    static let belly = Color(red: 0.98, green: 0.88, blue: 0.72)
    static let ear = Color(red: 0.98, green: 0.70, blue: 0.70)
}

/// Clyde's colours.
enum Clyde {
    static let fur = Color(red: 0.94, green: 0.97, blue: 1.0)
    static let shade = Color(red: 0.80, green: 0.87, blue: 0.95)
    static let face = Color(red: 0.55, green: 0.68, blue: 0.88)
    static let horn = Color(red: 0.98, green: 0.93, blue: 0.80)
}

/// The buddy's clothes, drawn in shapes and symbols at Pip's size `s`.
struct PipOutfitView: View {
    let outfit: PipOutfit
    let s: CGFloat

    var body: some View {
        ZStack {
            neck(outfit.neck).offset(y: s * 0.17)
            eyes(outfit.eyes).offset(y: -s * 0.1)
            head(outfit.head).offset(y: -s * 0.42)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func head(_ id: String?) -> some View {
        switch id {
        case "headphones":
            ZStack {
                Circle().trim(from: 0.5, to: 1).stroke(Color(white: 0.2), style: StrokeStyle(lineWidth: s * 0.05, lineCap: .round))
                    .frame(width: s * 0.96, height: s * 0.96)
                HStack(spacing: s * 0.8) {
                    Capsule().fill(Color.red.gradient).frame(width: s * 0.14, height: s * 0.24)
                    Capsule().fill(Color.red.gradient).frame(width: s * 0.14, height: s * 0.24)
                }
            }
            .offset(y: s * 0.42)
        case "partyhat":
            ZStack {
                Triangle().fill(LinearGradient(colors: [.pink, .purple], startPoint: .bottom, endPoint: .top))
                    .frame(width: s * 0.3, height: s * 0.36)
                Circle().fill(.yellow).frame(width: s * 0.1).offset(y: -s * 0.19)
                Circle().fill(.white.opacity(0.8)).frame(width: s * 0.05).offset(x: -s * 0.03, y: s * 0.06)
                Circle().fill(.white.opacity(0.8)).frame(width: s * 0.05).offset(x: s * 0.04, y: -s * 0.03)
            }
            .rotationEffect(.degrees(12))
            .offset(x: s * 0.05, y: -s * 0.04)
        case "beanie":
            ZStack {
                Ellipse().fill(Color.teal.gradient).frame(width: s * 0.58, height: s * 0.36).offset(y: s * 0.08)
                Capsule().fill(Color.teal.opacity(0.75)).frame(width: s * 0.62, height: s * 0.1).offset(y: s * 0.17)
                Circle().fill(.white).frame(width: s * 0.13).offset(y: -s * 0.11)
            }
        case "tophat":
            VStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    Rectangle().fill(Color(white: 0.12)).frame(width: s * 0.3, height: s * 0.3)
                    Rectangle().fill(Color.red).frame(width: s * 0.3, height: s * 0.05)
                }
                Capsule().fill(Color(white: 0.12)).frame(width: s * 0.5, height: s * 0.06)
            }
            .offset(y: -s * 0.04)
        case "wizard":
            ZStack {
                Triangle().fill(LinearGradient(colors: [.indigo, .purple], startPoint: .bottom, endPoint: .top))
                    .frame(width: s * 0.4, height: s * 0.5)
                Image(systemName: "star.fill").font(.system(size: s * 0.08)).foregroundStyle(.yellow).offset(x: -s * 0.04, y: s * 0.06)
                Image(systemName: "moon.fill").font(.system(size: s * 0.07)).foregroundStyle(.yellow).offset(x: s * 0.05, y: -s * 0.06)
                Capsule().fill(Color.indigo).frame(width: s * 0.6, height: s * 0.07).offset(y: s * 0.25)
            }
            .rotationEffect(.degrees(-8))
            .offset(y: -s * 0.1)
        case "crown":
            Image(systemName: "crown.fill")
                .font(.system(size: s * 0.3))
                .foregroundStyle(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom))
                .shadow(color: .yellow.opacity(0.6), radius: 6)
                .offset(y: -s * 0.02)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func eyes(_ id: String?) -> some View {
        switch id {
        case "sunglasses":
            HStack(spacing: s * 0.04) {
                RoundedRectangle(cornerRadius: s * 0.04).fill(Color(white: 0.1)).frame(width: s * 0.2, height: s * 0.13)
                RoundedRectangle(cornerRadius: s * 0.04).fill(Color(white: 0.1)).frame(width: s * 0.2, height: s * 0.13)
            }
            .overlay(Rectangle().fill(Color(white: 0.1)).frame(width: s * 0.44, height: s * 0.02).offset(y: -s * 0.04))
        case "stars":
            HStack(spacing: s * 0.06) {
                Image(systemName: "star.fill")
                Image(systemName: "star.fill")
            }
            .font(.system(size: s * 0.2))
            .foregroundStyle(LinearGradient(colors: [.pink, .purple], startPoint: .top, endPoint: .bottom))
        case "monocle":
            Circle().stroke(Color.yellow, lineWidth: s * 0.02).frame(width: s * 0.2)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.yellow).frame(width: s * 0.01, height: s * 0.2).offset(y: s * 0.19)
                }
                .offset(x: s * 0.15)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func neck(_ id: String?) -> some View {
        switch id {
        case "bowtie":
            HStack(spacing: 0) {
                Triangle().fill(Color.red).frame(width: s * 0.14, height: s * 0.12).rotationEffect(.degrees(90))
                Circle().fill(Color.red).frame(width: s * 0.06)
                Triangle().fill(Color.red).frame(width: s * 0.14, height: s * 0.12).rotationEffect(.degrees(-90))
            }
        case "scarf":
            ZStack {
                Capsule().fill(Color.red.gradient).frame(width: s * 0.6, height: s * 0.1)
                RoundedRectangle(cornerRadius: s * 0.03).fill(Color.red.gradient).frame(width: s * 0.1, height: s * 0.24)
                    .rotationEffect(.degrees(-10)).offset(x: s * 0.16, y: s * 0.12)
            }
        case "medal":
            VStack(spacing: -s * 0.01) {
                Triangle().fill(Color.blue).frame(width: s * 0.16, height: s * 0.1).rotationEffect(.degrees(180))
                Circle().fill(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom))
                    .frame(width: s * 0.14)
                    .overlay(Image(systemName: "music.note").font(.system(size: s * 0.07, weight: .bold)).foregroundStyle(.white))
            }
            .offset(y: s * 0.06)
        default:
            EmptyView()
        }
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

/// What Pip says: a glass speech bubble with a little tail pointing down
/// toward Pip.
struct SpeechBubble: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 26, weight: .bold, design: .rounded))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24).padding(.vertical, 18)
            .glassPanel(cornerRadius: 26, tint: tint)
            .overlay(alignment: .bottomLeading) {
                BubbleTail()
                    .fill(.regularMaterial)
                    .frame(width: 26, height: 18)
                    .offset(x: 44, y: 16)
            }
            .contentTransition(.interpolate)
            .animation(.spring(duration: 0.35, bounce: 0.3), value: text)
            .id(text)
            .transition(.scale(scale: 0.92, anchor: .bottomLeading).combined(with: .opacity))
    }
}

private struct BubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.2, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

#Preview {
    HStack {
        Pip(mood: .idle)
        Pip(mood: .talking)
        Pip(mood: .listening)
        Pip(mood: .cheering)
        Pip(mood: .oops)
    }
}
