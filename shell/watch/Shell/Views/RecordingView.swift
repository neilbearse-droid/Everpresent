import ShellCore
import SwiftUI

struct RecordingView: View {
    @EnvironmentObject var model: AppModel
    /// The app's single recorder, observed directly so time and level update.
    @ObservedObject var recorder: Recorder

    var body: some View {
        let r = recorder
        VStack(spacing: 8) {
            Text("To \(model.name(model.followUpAgent ?? model.roster.selectedID))")
                .font(.headline).lineLimit(1)

            Text(Duration.seconds(r.elapsed).formatted(.time(pattern: .minuteSecond)))
                .font(.system(.title, design: .rounded).monospacedDigit())
                .accessibilityLabel("Elapsed \(Int(r.elapsed)) seconds")

            // Measured input level: a bar plus text, not colour alone.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(.white).frame(width: geo.size.width * r.level)
                }
            }
            .frame(height: 6)
            .accessibilityLabel("Input level")
            .accessibilityValue(r.level < 0.05 ? "No sound" : "\(Int(r.level * 100)) per cent")

            if let warn = r.policy.remainingLabel(elapsed: r.elapsed) {
                Text(warn).font(.footnote.weight(.semibold))
            } else if r.level < 0.05 && r.elapsed > 2 {
                Text("Can't hear you").font(.footnote).foregroundStyle(.secondary)
            }

            HStack {
                Button(role: .destructive) {
                    r.discard()
                    model.path = []
                } label: {
                    Image(systemName: "trash").accessibilityLabel("Discard")
                }
                Button {
                    HapticsBridge.stop()
                    r.stop(incomplete: false)
                } label: {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!r.isRecording)
            }
        }
        .padding(.horizontal, 4)
        .navigationBarBackButtonHidden(r.isRecording)
        .onAppear { HapticsBridge.start() }
    }
}
