import SwiftUI

/// One minute of calm breathing before a performance: in for 4, out for 6.
/// A long out-breath slows the heart, which is what real performers use
/// to settle their nerves.
struct BreatheView: View {
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date?
    @State private var finished = false

    private let inhale = 4.0, exhale = 6.0, rounds = 6

    var body: some View {
        VStack(spacing: 28) {
            Text(finished ? "Calm and ready." : "Breathe with me").font(.display(44))
            TimelineView(.animation(paused: start == nil || finished)) { context in
                let t = start.map { context.date.timeIntervalSince($0) } ?? 0
                let cycle = inhale + exhale
                let phase = t.truncatingRemainder(dividingBy: cycle)
                let breathingIn = phase < inhale
                let size = breathingIn ? phase / inhale : 1 - (phase - inhale) / exhale
                let round = min(rounds, Int(t / cycle) + 1)
                VStack(spacing: 22) {
                    ZStack {
                        Circle().fill(player.tint.opacity(0.12)).frame(width: 360, height: 360)
                        Circle()
                            .fill(player.tint.gradient)
                            .frame(width: 140 + 220 * (start == nil || finished ? 0.4 : size),
                                   height: 140 + 220 * (start == nil || finished ? 0.4 : size))
                            .shadow(color: player.tint.opacity(0.5), radius: 30)
                        Pip(mood: finished ? .cheering : .idle, size: 110)
                    }
                    Text(start == nil ? "Sit tall, shoulders soft." : (finished ? "You're going to be great." :
                         (breathingIn ? "Breathe in… \(Int(inhale - phase) + 1)" : "And out… \(Int(cycle - phase) + 1)")))
                        .font(.title.bold())
                        .contentTransition(.numericText())
                    if start != nil && !finished {
                        Text("Breath \(round) of \(rounds)").font(.headline).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: round == rounds && phase >= cycle - 0.1) { _, done in if done { finish() } }
            }
            if start == nil {
                Button { start = Date() } label: {
                    Label("Begin", systemImage: "wind").font(.display(30)).padding(.horizontal, 24).padding(.vertical, 8)
                }
                .glassButton(prominent: true, tint: player.tint)
                .controlSize(.extraLarge)
                .voiceButton("Begin") { start = Date() }
            } else if finished {
                Button("Done", systemImage: "checkmark") { dismiss() }
                    .glassButton(prominent: true, tint: .green)
                    .controlSize(.extraLarge).font(.title3.bold())
                    .voiceButton("Done") { dismiss() }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground(player.tint)
        .navigationTitle("Calm breathing")
        .task(id: start) {
            // Backup timer, in case the screen was asleep.
            guard start != nil else { return }
            try? await Task.sleep(for: .seconds((inhale + exhale) * Double(rounds)))
            finish()
        }
    }

    private func finish() {
        guard !finished else { return }
        withAnimation(.spring) { finished = true }
        modelContext.insert(LessonResult(lessonID: "breathe", playedAt: Date(), stars: 0, accuracy: 0, wrongAttempts: 0,
                                         seconds: (inhale + exhale) * Double(rounds), profileID: player.currentID, mode: "breathe"))
        try? modelContext.save()
    }
}
