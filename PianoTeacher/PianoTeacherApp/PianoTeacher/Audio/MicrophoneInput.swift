import AVFoundation
import Foundation
import PianoEar
import Synchronization

/// Remembers the host time of the first audio buffer, so the analysis clock
/// can be tied to real time. Written from the audio thread.
final class HostClock: Sendable {
    private let firstHostTime = Atomic<UInt64>(0)

    func noteBuffer(hostTime: UInt64) {
        _ = firstHostTime.compareExchange(expected: 0, desired: hostTime, ordering: .relaxed)
    }

    var first: UInt64 { firstHostTime.load(ordering: .relaxed) }
    func reset() { firstHostTime.store(0, ordering: .relaxed) }
}

/// What the analysis queue reports to the UI.
struct EarUpdate: Sendable {
    /// The newest frame (sent about 30 times a second, and with every verdict).
    var frame: StrikeFrame?
    var verdicts: [Verdict]
    var notes: [NoteEvent]
    /// How loud each correctly played note or chord got (dB above floor).
    var loudness: [PeakMeter.Reading] = []
    /// Sounds the ear decided were someone talking or singing, not a key.
    var voices: Int = 0
}

/// Everything that runs on the analysis queue: the spectral analyser, the
/// checker and any raw-sample recording. All mutable state is only touched
/// on `queue` (hence `@unchecked Sendable`); the audio thread only writes
/// into `ring`.
final class ListeningPipeline: @unchecked Sendable {
    let queue = DispatchQueue(label: "PianoTeacher.analysis", qos: .userInteractive)
    let ring = SampleRingBuffer(capacity: 48000 * 2)
    let clock = HostClock()
    let config: EarConfig

    private var analyzer: SpectralAnalyzer?
    private let checker: ExpectationChecker
    private var tuning = Tuning.standard
    private var inputLatency: TimeInterval = 0
    private var originSet = false
    private var meter = PeakMeter()
    private var scratch = [Float](repeating: 0, count: 4096)
    private var timer: DispatchSourceTimer?
    private var onUpdate: (@Sendable (EarUpdate) -> Void)?
    private var lastUIUpdate = Date.distantPast

    private var recording: [Float] = []
    private var recordingTarget = 0
    private var recordingDone: (@Sendable ([Float]) -> Void)?

    private let noteContinuation: AsyncStream<NoteEvent>.Continuation

    init(config: EarConfig, notes: AsyncStream<NoteEvent>.Continuation) {
        self.config = config
        self.checker = ExpectationChecker(config: config)
        self.noteContinuation = notes
    }

    // MARK: Called from the main thread (each hops onto the queue)

    func setUpdateHandler(_ handler: @escaping @Sendable (EarUpdate) -> Void) {
        queue.async { self.onUpdate = handler }
    }

    func begin(sampleRate: Double, inputLatency: TimeInterval) {
        queue.async {
            // Throw away anything left over from a previous run.
            while self.scratch.withUnsafeMutableBufferPointer({ self.ring.read(into: $0.baseAddress!, maxCount: $0.count) }) > 0 {}
            self.clock.reset()
            self.originSet = false
            self.inputLatency = inputLatency
            self.analyzer = SpectralAnalyzer(sampleRate: sampleRate, config: self.config, tuning: self.tuning)
            self.checker.detector.reset()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
            t.setEventHandler { [unowned self] in self.pump() }
            t.resume()
            self.timer = t
        }
    }

    func end() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.analyzer = nil
            if let done = self.recordingDone {
                self.recordingDone = nil
                done(self.recording)
            }
        }
    }

    func expect(_ notes: Set<Int>) {
        queue.async { self.checker.expect(notes) }
    }

    func apply(_ calibration: Calibration?) {
        queue.async {
            self.checker.detector.noiseFloor = calibration?.noiseFloor
            self.tuning = calibration?.tuning ?? .standard
            self.analyzer?.setTuning(self.tuning)
        }
    }

    /// Records raw samples (for calibration and EarLab fixtures).
    func record(sampleCount: Int, completion: @escaping @Sendable ([Float]) -> Void) {
        queue.async {
            // A new recording replaces one in progress: hand that one back first
            // so whoever was waiting on it isn't left hanging.
            if let earlier = self.recordingDone {
                self.recordingDone = nil
                earlier(self.recording)
            }
            self.recording = []
            self.recording.reserveCapacity(sampleCount)
            self.recordingTarget = sampleCount
            self.recordingDone = completion
        }
    }

    /// Ends a recording early, handing over what was captured so far.
    func finishRecording() {
        queue.async {
            guard let done = self.recordingDone else { return }
            self.recordingDone = nil
            done(self.recording)
        }
    }

    // MARK: Analysis queue

    private func pump() {
        guard let analyzer else { return }
        if !originSet, clock.first != 0 {
            // Sample 0 entered the microphone at the first buffer's host time
            // minus the input latency.
            analyzer.timeOrigin = AVAudioTime.seconds(forHostTime: clock.first) - inputLatency
            originSet = true
        }
        var verdicts: [Verdict] = []
        var notes: [NoteEvent] = []
        var loudness: [PeakMeter.Reading] = []
        var latest: StrikeFrame?
        var voices = 0
        while true {
            let n = scratch.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: $0.count) }
            if n == 0 { break }
            if recordingDone != nil {
                recording.append(contentsOf: scratch[0..<min(n, recordingTarget - recording.count)])
                if recording.count >= recordingTarget, let done = recordingDone {
                    recordingDone = nil
                    done(recording)
                }
            }
            let frames = scratch.withUnsafeBufferPointer { analyzer.process(UnsafeBufferPointer(rebasing: $0[0..<n])) }
            for frame in frames {
                let sf = checker.detector.process(frame)
                voices += sf.voices.count
                if let reading = meter.process(sf) { loudness.append(reading) }
                if let v = checker.process(sf) {
                    verdicts.append(v)
                    if v.isCorrect { meter.start(keys: v.matched, onsetTime: v.onsetTime) }
                }
                let heard = NoteEventMapper.events(from: sf, config: config)
                for e in heard { noteContinuation.yield(e) }
                notes += heard
                latest = sf
            }
        }
        let now = Date()
        if let onUpdate, !verdicts.isEmpty || !notes.isEmpty || !loudness.isEmpty || voices > 0 || (latest != nil && now.timeIntervalSince(lastUIUpdate) > 1.0 / 30) {
            lastUIUpdate = now
            onUpdate(EarUpdate(frame: latest, verdicts: verdicts, notes: notes, loudness: loudness, voices: voices))
        }
    }
}

/// The v1 note source: the iPad's built-in microphone.
///
/// Start and stop from the main thread. The tap copies samples into a
/// lock-free ring buffer; all analysis happens on the pipeline's queue.
final class MicrophoneInput: NoteInputSource, @unchecked Sendable {
    enum MicError: LocalizedError {
        case noInput
        var errorDescription: String? { "No microphone input is available." }
    }

    let noteEvents: AsyncStream<NoteEvent>
    let pipeline: ListeningPipeline
    private let engine = AVAudioEngine()
    /// Speech recognition for voice buttons reads the same microphone.
    let voiceTap = VoiceTap()
    private let player = AVAudioPlayerNode()
    private(set) var sampleRate: Double = 48000
    private(set) var isRunning = false

    /// `.measurement` strips automatic gain control and other processing,
    /// which pitch analysis wants, but can be quieter. Toggle in EarLab and
    /// keep whichever measures better on the real piano.
    var useMeasurementMode = true

    init(config: EarConfig = .default) {
        let (stream, continuation) = AsyncStream.makeStream(of: NoteEvent.self, bufferingPolicy: .bufferingNewest(64))
        noteEvents = stream
        pipeline = ListeningPipeline(config: config, notes: continuation)
    }

    func start() throws {
        guard !isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        // Play and record: the teacher demonstrates through the speaker, and
        // the ear is told to judge nothing while it does (see EarSession.demo).
        try session.setCategory(.playAndRecord, mode: useMeasurementMode ? .measurement : .default,
                                options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)

        let input = engine.inputNode
        if input.isVoiceProcessingEnabled { try input.setVoiceProcessingEnabled(false) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicError.noInput }
        sampleRate = format.sampleRate

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 256, format: format,
                         block: Self.makeTap(ring: pipeline.ring, clock: pipeline.clock, voice: voiceTap))
        // The teacher's voice.
        if player.engine == nil { engine.attach(player) }
        let playFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        engine.prepare()
        try engine.start()
        isRunning = true
        pipeline.begin(sampleRate: sampleRate, inputLatency: session.inputLatency + session.ioBufferDuration)
    }

    /// Plays mono samples through the speaker and returns when they have
    /// been heard (or at once if the engine is not running).
    /// True when the audio engine itself is running (the system can stop
    /// it without telling us, for example when the audio route changes).
    var engineIsRunning: Bool { engine.isRunning }

    /// The engine, for its configuration-change notification.
    var audioEngine: AVAudioEngine { engine }

    func play(_ samples: [Float]) async {
        guard isRunning, engine.isRunning, !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        let player = self.player
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            player.scheduleBuffer(buffer, at: nil, options: [.interrupts], completionCallbackType: .dataPlayedBack) { _ in
                continuation.resume()
            }
            if !player.isPlaying { player.play() }
        }
    }

    /// Cuts a demonstration short.
    func stopPlaying() {
        player.stop()
    }

    func stop() {
        guard isRunning else { return }
        player.stop()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        pipeline.end()
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Built outside any actor so the block is not tied to the main actor
    /// (it runs on the audio thread). It only copies samples.
    private static func makeTap(ring: SampleRingBuffer, clock: HostClock, voice: VoiceTap) -> AVAudioNodeTapBlock {
        return { buffer, time in
            guard let channels = buffer.floatChannelData else { return }
            clock.noteBuffer(hostTime: time.hostTime)
            ring.write(channels[0], count: Int(buffer.frameLength))
            voice.append(buffer)       // voice buttons, when listening
        }
    }
}
