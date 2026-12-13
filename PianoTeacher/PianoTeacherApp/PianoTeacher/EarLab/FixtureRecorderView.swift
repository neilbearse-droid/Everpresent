import PianoEar
import SwiftUI

/// Records labelled WAV clips for PianoEar's test fixtures.
///
/// Each prompt records a clip with about a second of room silence first (the
/// harness measures the noise floor from it), then the playing. Clips are
/// saved as `Documents/Fixtures/<category>/<name>.wav` with a `.json` label
/// next to each, and shared as one zip through the share sheet.
struct FixtureRecorderView: View {
    struct Prompt: Identifiable, Hashable {
        let id: String              // file name stem
        let instruction: String
        let label: FixtureLabel
        let seconds: Double

        // FixtureLabel is not Hashable; the id is unique, so it is enough.
        static func == (a: Prompt, b: Prompt) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    @Environment(EarSession.self) private var ear
    @State private var index = 0
    @State private var phase: Phase = .idle
    @State private var savedCount = FixtureStore.count()
    @State private var archive: URL?
    @State private var problem: String?

    enum Phase: Equatable { case idle, getReady, play, saved }

    private let prompts = FixtureRecorderView.makePrompts()

    var body: some View {
        let prompt = prompts[index]
        VStack(spacing: 24) {
            MicStatusBanner()
            HStack {
                Text("Prompt \(index + 1) of \(prompts.count)  •  \(prompt.label.category)").foregroundStyle(.secondary)
                Spacer()
                Text("\(savedCount) clips saved").foregroundStyle(.secondary)
            }
            Spacer()
            Text(prompt.instruction)
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
            Text(phaseText)
                .font(.title)
                .foregroundStyle(phase == .play ? .green : .secondary)
            if phase == .getReady || phase == .play { LevelMeter() }
            if let problem { Text(problem).foregroundStyle(.orange) }
            Spacer()
            HStack(spacing: 20) {
                Button("Previous") { move(-1) }.disabled(index == 0 || isRecording)
                Button(phase == .saved ? "Record again" : "Record") { Task { await record(prompt) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRecording || ear.status != .running)
                Button("Next") { move(1) }.disabled(index == prompts.count - 1 || isRecording)
                Spacer()
                Button("Make zip to share") { makeArchive() }.disabled(savedCount == 0 || isRecording)
                if let archive {
                    ShareLink(item: archive) { Label("Share fixtures", systemImage: "square.and.arrow.up") }
                }
            }
            .font(.title3)
        }
        .padding(32)
        .navigationTitle("Record Fixtures")
        .onAppear { ear.acquire(); ear.expect([]) }
        .onDisappear { ear.release() }
    }

    private var isRecording: Bool { phase == .getReady || phase == .play }

    private var phaseText: String {
        switch phase {
        case .idle: "Press Record. Wait for \"Play now!\""
        case .getReady: "Stay quiet..."
        case .play: "Play now!"
        case .saved: "Saved. Press Next."
        }
    }

    private func move(_ delta: Int) {
        index = max(0, min(prompts.count - 1, index + delta))
        phase = .idle
        problem = nil
    }

    private func record(_ prompt: Prompt) async {
        problem = nil
        phase = .getReady
        // One continuous recording: ~1 s of silence, then the prompt to play.
        async let samples = ear.record(seconds: prompt.seconds)
        try? await Task.sleep(for: .milliseconds(1000))
        phase = .play
        let recorded = await samples
        var label = prompt.label
        label.a4Hz = ear.calibration?.tuning.a4Hz
        do {
            try FixtureStore.save(samples: recorded, sampleRate: ear.sampleRate, label: label, stem: prompt.id)
            savedCount = FixtureStore.count()
            archive = nil
            phase = .saved
        } catch {
            problem = "Could not save: \(error.localizedDescription)"
            phase = .idle
        }
    }

    private func makeArchive() {
        do { archive = try FixtureStore.zip() } catch { problem = "Could not make the zip: \(error.localizedDescription)" }
    }

    // MARK: Prompts

    static func makePrompts() -> [Prompt] {
        var p: [Prompt] = []
        func add(_ category: String, _ notes: [Int], strikes: Int = 1, dynamic: String = "medium", pedal: Bool = false,
                 _ instruction: String, seconds: Double = 4) {
            let stem = "\(category)_" + notes.map { Piano.name($0).replacingOccurrences(of: "#", with: "s") }.joined(separator: "-")
                + (strikes > 1 ? "_x\(strikes)" : "") + "_\(dynamic)" + (pedal ? "_pedal" : "")
            p.append(Prompt(id: stem, instruction: instruction,
                            label: FixtureLabel(category: category, notes: notes, strikes: strikes, dynamic: dynamic, pedal: pedal),
                            seconds: seconds))
        }
        func n(_ m: Int) -> String { Piano.name(m) }

        // Single notes: every white key C3...C6, plus a few black keys.
        for m in [48, 50, 52, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69, 71, 72, 74, 76, 77, 79, 81, 83, 84, 61, 66, 70, 78] {
            add("single", [m], "Play \(n(m)) once")
        }
        // Low bass, the weak spot.
        for m in [36, 40, 43, 45] { add("single", [m], "Play \(n(m)) once (low!)") }
        // Dynamics.
        for m in [55, 60, 67, 72] {
            add("soft", [m], dynamic: "soft", "Play \(n(m)) very softly")
            add("single", [m], dynamic: "loud", "Play \(n(m)) loudly")
        }
        // Repeated notes.
        for m in [60, 64, 67] { add("repeated", [m], strikes: 3, "Play \(n(m)) three times", seconds: 5) }
        // Intervals.
        for pair in [[60, 62], [60, 64], [60, 65], [60, 67], [60, 72], [48, 55], [64, 65], [55, 59], [48, 60]] {
            add("interval", pair, "Play \(n(pair[0])) and \(n(pair[1])) together")
        }
        // Triads.
        for chord in [[60, 64, 67], [53, 57, 60], [55, 59, 62], [57, 60, 64], [48, 52, 55], [64, 67, 72]] {
            add("triad", chord, "Play \(chord.map(n).joined(separator: ", ")) together")
        }
        // Pedal held.
        add("pedal", [60], strikes: 3, pedal: true, "Hold the right pedal down. Play C4 three times.", seconds: 5)
        add("pedal", [64], strikes: 3, pedal: true, "Hold the right pedal down. Play E4 three times.", seconds: 5)
        // Silence.
        add("silence", [], strikes: 0, "Stay quiet (just the room)", seconds: 4)
        add("silence", [], strikes: 0, dynamic: "talking", "Talk normally, don't play", seconds: 4)
        return p
    }
}

/// Where fixture clips live on the iPad.
enum FixtureStore {
    static var directory: URL {
        URL.documentsDirectory.appending(path: "Fixtures", directoryHint: .isDirectory)
    }

    static func save(samples: [Float], sampleRate: Double, label: FixtureLabel, stem: String) throws {
        let folder = directory.appending(path: label.category, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let base = folder.appending(path: "\(stem)_\(stamp)")
        try WAVFile.write(samples: samples, sampleRate: sampleRate, to: base.appendingPathExtension("wav"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(label).write(to: base.appendingPathExtension("json"))
    }

    static func count() -> Int {
        guard let e = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return 0 }
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "wav" }.count
    }

    /// Zips the Fixtures folder using the system's built-in "for uploading"
    /// file coordination (no third-party code needed).
    static func zip() throws -> URL {
        var result: URL?
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &coordinationError) { zipped in
            let destination = URL.temporaryDirectory.appending(path: "PianoTeacherFixtures.zip")
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: zipped, to: destination)
                result = destination
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
}
