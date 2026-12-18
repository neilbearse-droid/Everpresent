import SwiftUI

/// The "listen!" moment, impossible to miss: while the teacher plays
/// something to copy, the screen edge glows gold and a big banner says
/// LISTEN with hands-in-lap. When the teacher finishes, a green
/// "YOUR TURN!" burst. Sits over every screen (see PianoTeacherApp).
struct ListenCue: View {
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @State private var pulse = false
    @State private var showTurn = false
    @State private var turnTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            if ear.listening {
                // Glowing gold frame around the whole screen.
                RoundedRectangle(cornerRadius: 34)
                    .strokeBorder(Color.yellow, lineWidth: pulse ? 16 : 9)
                    .shadow(color: .orange.opacity(0.9), radius: pulse ? 30 : 12)
                    .ignoresSafeArea()
                    .transition(.opacity)
                VStack {
                    HStack(spacing: 18) {
                        Image(systemName: "ear.fill")
                            .font(.system(size: 54, weight: .bold))
                            .symbolEffect(.pulse, options: .repeating)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LISTEN")
                                .font(.display(48))
                            Text("Hands in your lap. \(player.buddy.name) is playing.")
                                .font(.title3.weight(.semibold))
                        }
                        Image(systemName: "speaker.wave.3.fill")
                            .font(.system(size: 40, weight: .bold))
                            .symbolEffect(.variableColor.iterative, options: .repeating)
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 32).padding(.vertical, 16)
                    .background(Capsule().fill(Color.yellow).shadow(color: .orange.opacity(0.7), radius: 20))
                    .scaleEffect(pulse ? 1.04 : 1)
                    .padding(.top, 24)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if showTurn {
                VStack(spacing: 6) {
                    Image(systemName: "hand.point.down.fill")
                        .font(.system(size: 70, weight: .bold))
                    Text("YOUR TURN!")
                        .font(.display(72))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 54).padding(.vertical, 26)
                .background(RoundedRectangle(cornerRadius: 40).fill(Color.green).shadow(color: .green.opacity(0.8), radius: 30))
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(!ear.listening && !showTurn)
        .animation(.spring(duration: 0.35, bounce: 0.35), value: ear.listening)
        .animation(.spring(duration: 0.35, bounce: 0.5), value: showTurn)
        .onChange(of: ear.listening) { _, now in
            if now {
                showTurn = false
                withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { pulse = true }
            } else {
                pulse = false
            }
        }
        .onChange(of: ear.yourTurnSerial) {
            turnTask?.cancel()
            showTurn = true
            turnTask = Task {
                try? await Task.sleep(for: .seconds(1.1))
                guard !Task.isCancelled else { return }
                showTurn = false
            }
        }
    }
}
