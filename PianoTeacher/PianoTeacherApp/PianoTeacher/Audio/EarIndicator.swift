import SwiftUI

/// A small live "I'm listening" chip: level bars that move with the room's
/// sound, or "Reconnecting…" while the watchdog restarts the microphone.
/// Lets the kids (and grown-ups) see at a glance that the ear is on.
struct EarIndicator: View {
    @Environment(EarSession.self) private var ear

    var body: some View {
        if let name = ear.keyboardName {
            // A digital piano: no guessing needed.
            Label(name, systemImage: "pianokeys")
                .font(.subheadline.bold())
                .lineLimit(1)
                .foregroundStyle(.green)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .glassCapsule()
                .accessibilityLabel("Listening to \(name)")
        } else {
            micChip
        }
    }

    private var micChip: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let alive = ear.status == .running && ear.secondsSinceSound < 0.8
            let level = alive ? Double(max(0, min(1, (ear.frame?.loudestDB ?? 0) / 30))) : 0
            let talking = alive && !ear.isDemonstrating && (ear.lastVoiceAt.map { Date().timeIntervalSince($0) < 1.5 } ?? false)
            HStack(spacing: 8) {
                Image(systemName: alive ? (ear.isDemonstrating ? "speaker.wave.2.fill" : "ear.fill") : "ear.trianglebadge.exclamationmark")
                    .font(.headline)
                if alive {
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(0..<5) { i in
                            let on = level > Double(i) / 5
                            Capsule()
                                .fill(on ? Color.green : Color.primary.opacity(0.15))
                                .frame(width: 4, height: 6 + CGFloat(i) * 4)
                        }
                    }
                    .animation(.easeOut(duration: 0.1), value: level)
                    if talking {
                        // The ear heard a voice and left it out.
                        Label("Ignoring talking", systemImage: "bubble.left.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                } else {
                    Text(ear.status == .running ? "Reconnecting…" : "Ear off").font(.subheadline.bold())
                }
            }
            .foregroundStyle(alive ? Color.green : Color.orange)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .glassCapsule()
            .accessibilityElement(children: .ignore)
            .animation(.easeInOut(duration: 0.2), value: talking)
            .accessibilityLabel(alive ? (talking ? "Listening, ignoring talking" : "Listening") : "Microphone reconnecting")
        }
    }
}
