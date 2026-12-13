import PianoEar
import QuartzCore
import SwiftUI

/// Free play: play anything and the app names the notes it hears. Fun, and
/// a quick check that the ear is working.
struct FreePlayView: View {
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player

    var body: some View {
        VStack(spacing: 24) {
            MicStatusBanner()
            Text("Play anything!")
                .font(.display(40))
                .foregroundStyle(.secondary)

            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let now = CACurrentMediaTime()
                let recent = ear.recentNotes.filter { now - $0.onsetTime < 1.5 }
                VStack(spacing: 24) {
                    // The newest notes, biggest last.
                    HStack(spacing: 22) {
                        ForEach(Array(ear.recentNotes.suffix(6).enumerated()), id: \.offset) { i, note in
                            let fresh = now - note.onsetTime < 1.5
                            let newest = i == min(5, ear.recentNotes.count - 1)
                            Text(Piano.name(note.midi).replacingOccurrences(of: "#", with: "♯"))
                                .font(.display(newest ? 92 : 50))
                                .foregroundStyle(fresh ? AnyShapeStyle(LinearGradient(colors: [.orange, .pink], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.secondary.opacity(0.5)))
                                .padding(.horizontal, newest ? 34 : 20).padding(.vertical, newest ? 18 : 10)
                                .glassPanel(cornerRadius: newest ? 36 : 24, tint: fresh ? .orange.opacity(0.3) : nil)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .animation(.spring(duration: 0.25), value: ear.recentNotes.count)

                    PianoKeyboardView(range: 36...96, expected: [], correct: Set(recent.map(\.midi)), wrong: [], showNames: true)
                        .frame(height: 140)
                        .keyboardTray()
                }
            }
        }
        .padding(24)
        .screenBackground(.orange)
        .navigationTitle("Free Play")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            ear.acquire()
            ear.expect([])
        }
        .onDisappear { ear.release() }
        .countsAsPractice("freePlay")
    }
}
