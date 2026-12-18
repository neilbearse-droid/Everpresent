import PianoEar
import SwiftData
import SwiftUI

/// Set up the piano: room noise, tuning, and a loud/soft level check.
/// Run once per piano; can be redone any time.
struct CalibrationView: View {
    enum Step: Int, CaseIterable {
        case intro, silence, tuning, loud, soft, done
    }

    @Environment(EarSession.self) private var ear
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .intro
    @State private var busy = false
    @State private var problem: String?
    @State private var floor: NoiseFloor?
    @State private var tuning: Tuning?
    @State private var loud: CalibrationAnalysis.LevelCheck?
    @State private var soft: CalibrationAnalysis.LevelCheck?

    var body: some View {
        VStack(spacing: 28) {
            MicStatusBanner()
            StepDots(current: step.rawValue, count: Step.allCases.count)
            Spacer()
            VStack(spacing: 18) {
                Text(title).font(.display(42, weight: .bold)).multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                Text(detail).font(.title2).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 700)
                // Never played before? Show exactly which key.
                if let key = keyToPlay {
                    PianoKeyboardView(range: 53...76, expected: [key], showNames: true)
                        .frame(maxWidth: 620)
                        .frame(height: 110)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    Text("The glowing key, near the middle of your piano.")
                        .font(.headline).foregroundStyle(.secondary)
                }
            }
            .padding(36)
            .glassPanel(cornerRadius: 40)
            .animation(.smooth, value: step)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.title3).foregroundStyle(.orange)
            }
            if busy {
                ProgressView().controlSize(.large)
                LevelMeter()
            }
            Spacer()
            Button(action: advance) {
                Text(buttonTitle).font(.title2.bold()).frame(minWidth: 260).padding(.vertical, 8)
            }
            .glassButton(prominent: true, tint: .purple)
            .controlSize(.extraLarge)
            .disabled(busy || ear.status != .running)
        }
        .padding(40)
        .screenBackground(.purple)
        .navigationTitle("Set Up the Piano")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: Route.timingCheck) {
                    Label("Timing Check", systemImage: "metronome")
                }
            }
        }
        .onAppear { ear.acquire(); ear.expect([]) }
        .onDisappear { ear.release() }
    }

    private var keyToPlay: Int? {
        switch step {
        case .tuning: 69
        case .loud, .soft: 60
        default: nil
        }
    }

    private var title: String {
        switch step {
        case .intro: "Let's set up your piano"
        case .silence: "Shh, quiet please"
        case .tuning: "Play the A above middle C"
        case .loud: "Play middle C loudly"
        case .soft: "Now play middle C very softly"
        case .done: "All set!"
        }
    }

    private var detail: String {
        switch step {
        case .intro:
            "Put the iPad on the music stand where it will sit during lessons. A grown-up can help with this part. It takes about 30 seconds."
        case .silence:
            busy ? "Listening to the room for 2 seconds..." : "When you press Start, keep the room quiet for 2 seconds."
        case .tuning:
            busy ? "Listening..." : "Find the group of THREE black keys nearest the middle of the piano. Press Start, then play the white key between the 2nd and 3rd of them, once, and let it ring."
        case .loud:
            busy ? "Listening..." : "Middle C is the white key just left of the two black keys nearest the middle of the piano. Press Start, then play it as loudly as you comfortably can."
        case .soft:
            busy ? "Listening..." : "Press Start, then play middle C as softly as you can while still making a sound."
        case .done:
            summary
        }
    }

    private var buttonTitle: String {
        switch step {
        case .intro: "Begin"
        case .done: "Save"
        default: busy ? "Listening..." : "Start"
        }
    }

    private var summary: String {
        var lines: [String] = []
        if let tuning {
            let cents = Int(tuning.centsFrom440.rounded())
            lines.append(String(format: "Your piano's A is %.1f Hz", tuning.a4Hz) + (abs(cents) < 3 ? ", right in tune." : " (\(abs(cents)) cents \(cents < 0 ? "flat" : "sharp")). I'll listen for that."))
        }
        if let loud, let soft {
            lines.append(String(format: "Loud note: %.0f dB above the room. Soft note: %.0f dB above the room.", loud.marginDB, soft.marginDB))
        }
        return lines.joined(separator: "\n")
    }

    private func advance() {
        problem = nil
        switch step {
        case .intro: step = .silence
        case .silence: Task { await measureSilence() }
        case .tuning: Task { await measureTuning() }
        case .loud, .soft: Task { await measureLevel() }
        case .done: save()
        }
    }

    // MARK: Measurements

    private func measureSilence() async {
        busy = true
        defer { busy = false }
        let samples = await ear.record(seconds: 2.0)
        let frames = await analyze(samples, tuning: .standard)
        guard let measured = NoiseFloor.measure(from: frames, percentile: ear.config.floorPercentile, marginDB: ear.config.floorMarginDB) else {
            problem = "I didn't get any sound from the microphone. Try again."
            return
        }
        floor = measured
        step = .tuning
    }

    private func measureTuning() async {
        busy = true
        defer { busy = false }
        let samples = await ear.record(seconds: 3.0)
        let rate = ear.sampleRate
        let result = await Task.detached { CalibrationAnalysis.estimateTuning(samples: samples, sampleRate: rate) }.value
        switch result {
        case .ok(let t):
            tuning = t
            step = .loud
        case .noNote:
            problem = "I didn't hear a clear note. Play the A once more, a bit louder."
        case .outOfRange(let hz):
            problem = String(format: "That sounded like %.0f Hz, which isn't the A above middle C. Try again.", hz)
        }
    }

    private func measureLevel() async {
        guard let floor else { step = .silence; return }
        busy = true
        defer { busy = false }
        let samples = await ear.record(seconds: 2.5)
        let frames = await analyze(samples, tuning: tuning ?? .standard)
        let check = CalibrationAnalysis.levelCheck(frames: frames, midi: 60, floor: floor, config: ear.config)
        if check.isClipping {
            problem = "That was so loud it distorted. Move the iPad a little further away or play a bit softer."
            return
        }
        if step == .loud {
            guard check.isUsable else {
                problem = "That was too quiet for me. Is the iPad on the music stand? Try again."
                return
            }
            loud = check
            step = .soft
        } else {
            soft = check
            if !check.isUsable {
                problem = "I can barely hear notes that soft. That's OK, but ask the kids not to play too quietly."
            }
            step = .done
        }
    }

    private func analyze(_ samples: [Float], tuning: Tuning) async -> [AnalysisFrame] {
        let rate = ear.sampleRate
        let config = ear.config
        return await Task.detached {
            let analyzer = SpectralAnalyzer(sampleRate: rate, config: config, tuning: tuning)
            return analyzer.process(samples).filter(\.isWarm)
        }.value
    }

    private func save() {
        guard let floor, let tuning else { return }
        let calibration = Calibration(noiseFloor: floor, tuning: tuning)
        modelContext.insert(PianoSetup(calibration: calibration))
        try? modelContext.save()
        ear.apply(calibration)
        dismiss()
    }
}

private struct StepDots: View {
    let current: Int
    let count: Int
    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<count, id: \.self) { i in
                Circle().fill(i <= current ? Color.accentColor : Color.gray.opacity(0.3)).frame(width: 12, height: 12)
            }
        }
    }
}

/// A simple input level bar (dBFS of the newest hop).
struct LevelMeter: View {
    @Environment(EarSession.self) private var ear
    var body: some View {
        let db = Double(ear.frame?.frame.rmsDB ?? -100)
        let fraction = max(0, min(1, (db + 80) / 70))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.2))
                Capsule().fill(fraction > 0.9 ? Color.red : Color.green).frame(width: geo.size.width * fraction)
            }
        }
        .frame(width: 300, height: 12)
    }
}
