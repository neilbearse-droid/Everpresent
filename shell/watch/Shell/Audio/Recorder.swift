import AVFoundation
import Foundation
import ShellCore

/// Tap-to-start, tap-to-stop capture with AVAudioRecorder: mono AAC in M4A at
/// the session's native sample rate. An interruption or loss of the session
/// stops capture and keeps what was recorded, labelled incomplete.
@MainActor
final class Recorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum Permission { case unknown, granted, denied }

    struct Finished {
        let url: URL
        let duration: TimeInterval
        let incomplete: Bool
    }

    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    /// 0...1, from measured input power.
    @Published private(set) var level: Double = 0
    @Published private(set) var permission: Permission = .unknown
    @Published private(set) var signal: RecordingPolicy.Signal = .ok

    let policy = RecordingPolicy()
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var started: Date?
    var onFinish: (@MainActor (Finished) -> Void)?

    override init() {
        super.init()
        refreshPermission()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(sessionLost(_:)), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    func refreshPermission() {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: permission = .granted
        case .denied: permission = .denied
        default: permission = .unknown
        }
    }

    func requestPermission() async -> Bool {
        let granted = await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { cont.resume(returning: $0) }
        }
        permission = granted ? .granted : .denied
        return granted
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        let rate = session.sampleRate > 0 ? session.sampleRate : 44_100
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let r = try AVAudioRecorder(url: url, settings: settings)
        r.delegate = self
        r.isMeteringEnabled = true
        guard r.record() else { throw CocoaError(.fileWriteUnknown) }
        recorder = r
        started = Date()
        elapsed = 0
        signal = .ok
        isRecording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let r = recorder, let started else { return }
        r.updateMeters()
        let db = Double(r.averagePower(forChannel: 0))  // -160...0
        level = max(0, min(1, (db + 50) / 50))
        elapsed = Date().timeIntervalSince(started)
        let s = policy.evaluate(elapsed: elapsed)
        if s != signal {
            signal = s
            if s == .warn { HapticsBridge.warning() }
        }
        if s == .stop { stop(incomplete: false) }
    }

    /// Stops and hands the clip over. `incomplete` marks an interrupted clip.
    func stop(incomplete: Bool) {
        guard let r = recorder else { return }
        let duration = r.currentTime > 0 ? r.currentTime : elapsed
        let url = r.url
        r.stop()
        finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        onFinish?(Finished(url: url, duration: duration, incomplete: incomplete))
    }

    /// Stops and throws the clip away.
    func discard() {
        guard let r = recorder else { return }
        r.stop()
        r.deleteRecording()
        finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        recorder = nil
        isRecording = false
        level = 0
    }

    @objc private nonisolated func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        Task { @MainActor in self.stop(incomplete: true) }
    }

    @objc private nonisolated func sessionLost(_ note: Notification) {
        Task { @MainActor in self.stop(incomplete: true) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in self.stop(incomplete: true) }
    }
}
