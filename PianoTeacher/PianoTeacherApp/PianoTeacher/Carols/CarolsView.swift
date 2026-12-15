import PianoLessons
import SwiftData
import SwiftUI

/// Holiday Carols: every carol in one place, easiest first, open to every
/// player whatever their level. Snow falls while you choose.
struct CarolsView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query private var results: [LessonResult]

    var body: some View {
        let finished = Set(results.filter { player.owns($0.profileID) && $0.stars > 0 }.map(\.lessonID))
        let next = Carols.next(finished: finished)
        ZStack {
            Snowfall().allowsHitTesting(false)
            HStack(alignment: .top, spacing: 28) {
                VStack(spacing: 18) {
                    ZStack(alignment: .top) {
                        Pip(mood: next == nil ? .cheering : .talking, size: 140)
                        Text("🎅").font(.system(size: 54)).rotationEffect(.degrees(-18)).offset(x: 26, y: -30)
                    }
                    SpeechBubble(text: next.map { "Let's start with \($0.title). \($0.hook)" }
                                 ?? "You've played every carol! Time for a Family Concert?")
                        .font(.title3)
                    VStack(spacing: 4) {
                        Text("\(finished.intersection(Carols.all.map(\.lessonID)).count) of \(Carols.all.count)")
                            .font(.display(48))
                        Text("CAROLS LEARNED").font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .glassPanel(cornerRadius: 28, tint: .red)
                    if next == nil {
                        Button("Plan a concert", systemImage: "music.mic") { path.append(.concert) }
                            .glassButton(prominent: true, tint: .green)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: 360)

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("Holiday Carols").font(.display(40))
                        Text("Every carol is open, whatever level you're at. Start easy and work your way up.")
                            .font(.headline).foregroundStyle(.secondary)
                        ForEach(Carols.Level.allCases, id: \.self) { level in
                            let carols = Carols.all.filter { $0.level == level }
                            VStack(alignment: .leading, spacing: 12) {
                                Text(level.rawValue).font(.display(24))
                                ForEach(carols) { carol in
                                    row(carol, done: finished.contains(carol.lessonID), isNext: carol.id == next?.id)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
            }
            .padding(28)
        }
        .screenBackground(.red)
        .navigationTitle("Holiday Carols")
    }

    private func row(_ carol: Carols.Carol, done: Bool, isNext: Bool) -> some View {
        let go = { path.append(.teach(carol.lessonID)) }
        return HStack(spacing: 16) {
            Text(done ? "⭐️" : (isNext ? "🎁" : "🎄")).font(.system(size: 36)).frame(width: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(carol.title).font(.title3.bold())
                Text(carol.hook).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button(done ? "Play again" : "Learn it", systemImage: done ? "arrow.counterclockwise" : "play.fill", action: go)
                .glassButton(prominent: isNext, tint: isNext ? .green : nil)
                .voiceButton("Learn it", enabled: isNext, action: go)
        }
        .font(.headline)
        .padding(18)
        .glassPanel(cornerRadius: 24, tint: isNext ? .green.opacity(0.15) : nil)
    }
}

/// Gentle falling snow, drawn in a Canvas.
struct Snowfall: View {
    private struct Flake { let x: Double; let speed: Double; let size: Double; let drift: Double; let phase: Double }
    // Made once, so the flakes don't jump when the screen redraws.
    @State private var flakes: [Flake] = (0..<70).map { _ in
        Flake(x: .random(in: 0...1), speed: .random(in: 0.03...0.08), size: .random(in: 3...8),
              drift: .random(in: 8...26), phase: .random(in: 0...1))
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                for f in flakes {
                    let y = (f.phase + t * f.speed).truncatingRemainder(dividingBy: 1) * (size.height + 20) - 10
                    let x = f.x * size.width + sin(t * 0.8 + f.phase * 6) * f.drift
                    let rect = CGRect(x: x, y: y, width: f.size, height: f.size)
                    context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.75)))
                }
            }
        }
        .ignoresSafeArea()
    }
}
