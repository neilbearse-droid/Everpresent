import PianoEar
import SwiftUI

/// Debug screen: what the iPad hears, live.
///
/// - The keyboard heat map shows each key's salience above its noise floor
///   (0 to 40 dB). Keys that strike flash.
/// - The onset light blinks on every spectral-flux onset.
/// - "Expect" runs the real checker against a note you pick and logs verdicts.
struct EarLabView: View {
    @Environment(EarSession.self) private var ear
    @Binding var path: [Route]
    @State private var expected: Int?
    @State private var verdictLog: [String] = []
    @State private var lastOnset = Date.distantPast
    @State private var flashing: Set<Int> = []

    var body: some View {
        @Bindable var ear = ear
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                MicStatusBanner()
                HStack(spacing: 24) {
                    statusBlock
                    Spacer()
                    Toggle("Measurement mode", isOn: $ear.measurementMode).fixedSize()
                    Button("Record fixtures") { path.append(.fixtureRecorder) }
                        .buttonStyle(.borderedProminent)
                }

                Text("Salience above noise floor").font(.headline)
                PianoKeyboardView(range: 36...96, correct: flashing, showNames: true, heat: heat)
                    .frame(height: 150)

                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Heard").font(.headline)
                        Text(ear.recentNotes.suffix(12).reversed().map { "\(Piano.name($0.midi)) (\(Int($0.confidence * 100))%)" }.joined(separator: "  "))
                            .font(.body.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Expect").font(.headline)
                            Menu(expected.map { Piano.name($0) } ?? "nothing") {
                                Button("nothing") { setExpected(nil) }
                                ForEach(Array(stride(from: 84, through: 36, by: -1)), id: \.self) { m in
                                    Button(Piano.name(m)) { setExpected(m) }
                                }
                            }
                        }
                        ForEach(Array(verdictLog.suffix(8).reversed().enumerated()), id: \.offset) { _, line in
                            Text(line).font(.body.monospaced())
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(24)
        }
        .navigationTitle("EarLab")
        .onAppear { ear.acquire(); setExpected(expected) }
        .onDisappear { ear.release() }
        .onChange(of: ear.verdictSerial) {
            guard let v = ear.lastVerdict else { return }
            let ms = Int((v.decidedAt - v.onsetTime) * 1000)
            let verdict = v.isCorrect ? "✅ \(names(v.matched))" : "❌ heard \(names(v.matched)) wrong \(names(v.wrong))"
            verdictLog.append("\(verdict)  (\(ms) ms after onset)")
            if let e = expected { ear.expect([e]) }   // keep listening for the next attempt
        }
        .onChange(of: ear.frame?.time) {
            guard let f = ear.frame else { return }
            if f.frame.isOnset { lastOnset = Date() }
            if !f.strikes.isEmpty {
                let struck = Set(f.strikes.map(\.midi))
                flashing.formUnion(struck)
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    flashing.subtract(struck)
                }
            }
        }
    }

    private var statusBlock: some View {
        let f = ear.frame
        return HStack(spacing: 18) {
            Circle()
                .fill(Date().timeIntervalSince(lastOnset) < 0.15 ? Color.red : Color.gray.opacity(0.3))
                .frame(width: 22, height: 22)
                .accessibilityLabel("onset")
            VStack(alignment: .leading) {
                Text(String(format: "%.0f Hz  •  level %.0f dBFS  •  flux %.1f", ear.sampleRate, f?.frame.rmsDB ?? -100, f?.frame.flux ?? 0))
                Text("\(ear.calibration == nil ? "not calibrated (auto floor)" : String(format: "A4 = %.1f Hz", ear.calibration!.tuning.a4Hz))  •  dropped \(ear.droppedSamples)  •  restarts \(ear.restarts)  •  voices ignored \(ear.voicesIgnored)")
                    .foregroundStyle(.secondary)
            }
            .font(.callout.monospaced())
        }
    }

    private var heat: [Int: Double] {
        guard let f = ear.frame, f.isReady else { return [:] }
        var out: [Int: Double] = [:]
        for m in 36...96 {
            let above = Double(f.aboveFloorDB[Piano.index(m)])
            if above > 0 { out[m] = min(1, above / 40) }
        }
        return out
    }

    private func setExpected(_ midi: Int?) {
        expected = midi
        ear.expect(midi.map { [$0] } ?? [])
    }

    private func names(_ notes: Set<Int>) -> String {
        notes.isEmpty ? "-" : notes.sorted().map { Piano.name($0) }.joined(separator: "+")
    }
}
