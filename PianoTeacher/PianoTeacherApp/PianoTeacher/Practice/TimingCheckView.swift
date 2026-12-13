import PianoEar
import PianoLessons
import QuartzCore
import SwiftUI

/// Tap-along latency check for Play mode: the kid plays middle C on each
/// of eight beats. The typical gap between the beat on screen and the
/// onset the ear reports is saved and taken off every Play-mode note, so
/// "on time" means on time as the kid sees it.
struct TimingCheckView: View {
    enum Phase: Equatable { case idle, running, done(Double?) }

    @Environment(EarSession.self) private var ear
    @AppStorage("latencyOffset") private var latency = 0.03
    @State private var phase: Phase = .idle
    @State private var start: Double = 0
    @State private var onsets: [Double] = []

    private let secondsPerBeat = 0.75      // 80 beats a minute
    private let countIn = 4
    private let taps = 8

    var body: some View {
        VStack(spacing: 28) {
            MicStatusBanner()
            Text("Timing Check").font(.display(48))
            Text("Play middle C on every beat, in time with the big dot. Four beats to get ready, then eight to play.")
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 640)

            TimelineView(.animation(paused: phase != .running)) { context in
                let t = CACurrentMediaTime() + context.date.timeIntervalSinceNow - start
                let beat = phase == .running ? t / secondsPerBeat - Double(countIn) : -Double(countIn)
                VStack(spacing: 18) {
                    MetronomeView(beat: beat, beatsPerBar: 4, running: phase == .running)
                        .scaleEffect(2)
                        .frame(height: 100)
                    Text(phase == .running ? (beat < 0 ? "Get ready…" : "Play! \(min(taps, max(0, Int(beat) + 1))) of \(taps)") : " ")
                        .font(.title.bold())
                }
            }

            switch phase {
            case .idle:
                Button("Start", systemImage: "play.fill") { begin() }
                    .glassButton(prominent: true, tint: .teal).controlSize(.extraLarge).font(.title2.bold())
                    .disabled(ear.status != .running)
                Text("Saved timing: \(Int((latency * 1000).rounded())) ms").foregroundStyle(.secondary)
            case .running:
                Text("Heard \(onsets.count) notes").font(.title3).foregroundStyle(.secondary)
            case .done(let result):
                if let result {
                    Text("Done! Your timing offset is \(Int((result * 1000).rounded())) ms. Saved.")
                        .font(.title2.bold()).foregroundStyle(.green)
                } else {
                    Text("I didn't hear enough notes near the beats. Try again, playing middle C a little louder.")
                        .font(.title3).foregroundStyle(.orange).multilineTextAlignment(.center)
                }
                Button("Again", systemImage: "arrow.counterclockwise") { begin() }
                    .glassButton().controlSize(.extraLarge)
            }
            Spacer()
        }
        .padding(40)
        .screenBackground(.teal)
        .navigationTitle("Timing Check")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { ear.acquire(); ear.expect([]) }
        .onDisappear { ear.expect([]); ear.release() }
        .onChange(of: ear.verdictSerial) {
            guard phase == .running, let v = ear.lastVerdict, v.isCorrect else { return }
            onsets.append(v.onsetTime)
            ear.expect([60])        // listen for the next strike
        }
    }

    private func begin() {
        onsets = []
        start = CACurrentMediaTime() + 0.3
        phase = .running
        ear.expect([60])
        Task {
            let total = Double(countIn + taps) * secondsPerBeat + 1.0
            try? await Task.sleep(for: .seconds(total + 0.3))
            finish()
        }
    }

    private func finish() {
        guard phase == .running else { return }
        ear.expect([])
        let beats = (countIn..<(countIn + taps)).map { start + Double($0) * secondsPerBeat }
        let result = LatencyEstimator.estimate(onsets: onsets, beats: beats)
        if let result { latency = min(max(result, -0.1), 0.35) }
        phase = .done(result)
    }
}
