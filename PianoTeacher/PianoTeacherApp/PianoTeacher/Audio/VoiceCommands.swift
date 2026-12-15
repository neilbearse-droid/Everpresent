import AVFoundation
import Observation
import PianoLessons
import Speech
import SwiftUI

/// Lets the tap on the microphone feed speech recognition too. The audio
/// thread appends every buffer to the current request, if there is one.
final class VoiceTap: @unchecked Sendable {
    /// A non-Sendable request, handed across threads under the lock.
    struct Box: @unchecked Sendable { let request: SFSpeechAudioBufferRecognitionRequest }

    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ box: Box?) {
        lock.lock(); request = box?.request; lock.unlock()
    }

    /// Called on the audio thread.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.append(buffer)
    }
}

/// Voice buttons. While a button marked `.voiceButton("Let's go!")` is on
/// screen, saying its words presses it, so a kid can keep both hands on the
/// keys. Recognition runs on the iPad only (never the network), and only
/// while such a button is showing. A grown-up can turn it off.
@MainActor
@Observable
final class VoiceCommands {
    /// True while speech recognition is listening for button words.
    private(set) var isListening = false
    /// The label just said, for a moment (buttons flash when pressed by voice).
    private(set) var lastHeard: String?

    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: "voiceButtons") }
    }

    private struct Command {
        var label: String
        var action: () -> Void
        var order: Int
    }

    @ObservationIgnored private let ear: EarSession
    @ObservationIgnored private var commands: [UUID: Command] = [:]
    @ObservationIgnored private var nextOrder = 0
    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var holdingEar = false
    @ObservationIgnored private var authorised: Bool?
    @ObservationIgnored private var supervisor: Task<Void, Never>?

    init(ear: EarSession) {
        self.ear = ear
        enabled = UserDefaults.standard.object(forKey: "voiceButtons") as? Bool ?? true
    }

    // MARK: Buttons

    func register(_ id: UUID, label: String, action: @escaping () -> Void) {
        nextOrder += 1
        commands[id] = Command(label: label, action: action, order: nextOrder)
        startSupervising()
    }

    /// Keeps the action current (it can capture state that changes).
    func refresh(_ id: UUID, label: String, action: @escaping () -> Void) {
        guard commands[id] != nil else { return }
        commands[id]?.label = label
        commands[id]?.action = action
    }

    func unregister(_ id: UUID) {
        commands[id] = nil
    }

    // MARK: Listening

    private var wanted: Bool { enabled && !commands.isEmpty }

    /// Twice a second: listen when buttons want it and the ear is running,
    /// stop when not. Simple, and it survives the ear restarting.
    private func startSupervising() {
        guard supervisor == nil else { return }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "smokeRoute") != nil { return }   // no prompts in CI
        #endif
        supervisor = Task { [weak self] in
            var idleTicks = 0
            while !Task.isCancelled {
                guard let self else { return }
                if self.wanted {
                    idleTicks = 0
                    await self.ensureListening()
                } else {
                    self.stopRecognition()
                    idleTicks += 1
                    // Let go of the microphone a moment after the last button goes.
                    if idleTicks >= 3 && self.holdingEar { self.holdingEar = false; self.ear.release() }
                    if idleTicks > 20 { self.supervisor = nil; return }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func ensureListening() async {
        if authorised == nil { authorised = await Self.authorise() }
        guard authorised == true, let recognizer, recognizer.supportsOnDeviceRecognition else { return }
        if !holdingEar { holdingEar = true; ear.acquire() }
        guard ear.status == .running, recognizer.isAvailable else { return }
        // Recognition tasks stop on their own after about a minute: renew them.
        if task != nil && Date().timeIntervalSince(startedAt) > 50 { stopRecognition() }
        if task == nil { startRecognition(recognizer) }
    }

    private static func authorise() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        default:
            return await withCheckedContinuation { done in
                SFSpeechRecognizer.requestAuthorization { status in done.resume(returning: status == .authorized) }
            }
        }
    }

    private func startRecognition(_ recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true      // never leaves the iPad
        request.shouldReportPartialResults = true
        request.taskHint = .confirmation
        request.addsPunctuation = false
        request.contextualStrings = commands.values.map(\.label)
        self.request = request
        generation += 1
        let gen = generation
        startedAt = Date()
        ear.voiceTap.set(VoiceTap.Box(request: request))
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = error != nil || (result?.isFinal ?? false)
            Task { @MainActor in self?.heard(text, finished: finished, generation: gen) }
        }
        isListening = true
    }

    private func stopRecognition() {
        guard task != nil || request != nil else { isListening = false; return }
        // Results already queued from this transcript must not fire again.
        generation += 1
        ear.voiceTap.set(nil)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        isListening = false
    }

    private func heard(_ text: String?, finished: Bool, generation gen: Int) {
        guard gen == generation else { return }
        if let text, wanted {
            let live = commands.values.sorted { $0.order > $1.order }
            if let label = VoiceMatch.match(text, labels: live.map(\.label)),
               let command = live.first(where: { $0.label == label }) {
                // Start a fresh transcript so the same words cannot fire twice.
                stopRecognition()
                lastHeard = label
                command.action()
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1.2))
                    if self?.lastHeard == label { self?.lastHeard = nil }
                }
                return
            }
        }
        if finished { stopRecognition() }   // the supervisor starts a new one
    }
}

/// Marks a button as one that can be pressed by saying its words.
private struct VoiceButton: ViewModifier {
    let label: String
    let enabled: Bool
    let action: () -> Void
    @Environment(VoiceCommands.self) private var voice
    @State private var id = UUID()

    func body(content: Content) -> some View {
        let _ = voice.refresh(id, label: label, action: action)
        let live = enabled && voice.isListening
        content
            .overlay(alignment: .topTrailing) {
                if live {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Circle().fill(.green.gradient))
                        .shadow(color: .green.opacity(0.5), radius: 4)
                        .offset(x: 8, y: -8)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
            .scaleEffect(voice.lastHeard == label ? 1.08 : 1)
            .animation(.spring(duration: 0.3), value: live)
            .animation(.spring(duration: 0.25, bounce: 0.5), value: voice.lastHeard)
            .onAppear { if enabled { voice.register(id, label: label, action: action) } }
            .onDisappear { voice.unregister(id) }
            .onChange(of: enabled) { _, on in
                if on { voice.register(id, label: label, action: action) } else { voice.unregister(id) }
            }
            .accessibilityHint(enabled ? "Or say \u{201C}\(label)\u{201D}" : "")
    }
}

extension View {
    /// Saying `label` presses this button (see `VoiceCommands`).
    func voiceButton(_ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        modifier(VoiceButton(label: label, enabled: enabled, action: action))
    }
}
