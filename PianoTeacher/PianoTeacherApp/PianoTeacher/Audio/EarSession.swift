import AVFoundation
import Foundation
import Observation
import PianoEar
import PianoLessons
import UIKit

/// The app's single listening session, shared through the SwiftUI
/// environment. Screens that listen call `acquire()` when they appear and
/// `release()` when they go away; the microphone runs while anyone holds it.
@MainActor
@Observable
final class EarSession {
    enum Status: Equatable {
        case stopped
        case running
        case needsPermission
        case failed(String)
    }

    private(set) var status: Status = .stopped
    /// Newest analysis frame (about 30 per second), for EarLab and meters.
    private(set) var frame: StrikeFrame?
    /// The most recent verdict. Watch `verdictSerial` with `onChange`.
    private(set) var lastVerdict: Verdict?
    private(set) var verdictSerial = 0
    /// The last few notes heard (free play / EarLab).
    private(set) var recentNotes: [NoteEvent] = []
    private(set) var calibration: Calibration?

    /// Audio session mode (see `MicrophoneInput.useMeasurementMode`).
    var measurementMode: Bool {
        didSet {
            UserDefaults.standard.set(measurementMode, forKey: "measurementMode")
            mic.useMeasurementMode = measurementMode
            restartIfRunning()
        }
    }

    var sampleRate: Double { mic.sampleRate }
    var droppedSamples: Int { mic.pipeline.ring.droppedSamples }
    var config: EarConfig { mic.pipeline.config }

    @ObservationIgnored private let mic = MicrophoneInput()
    @ObservationIgnored private var holders = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        measurementMode = UserDefaults.standard.object(forKey: "measurementMode") as? Bool ?? true
        mic.useMeasurementMode = measurementMode
        mic.pipeline.setUpdateHandler { [weak self] update in
            Task { @MainActor in self?.apply(update) }
        }
        observeAudioSession()
    }

    // MARK: Listening

    func acquire() {
        holders += 1
        if holders == 1 { Task { await start() } }
    }

    func release() {
        holders = max(0, holders - 1)
        if holders == 0 { stop() }
    }

    /// Notes the lesson expects next. Pass `[]` to judge nothing.
    func expect(_ notes: Set<Int>) {
        mic.pipeline.expect(notes)
    }

    /// Records raw microphone samples (the microphone must be running).
    func record(seconds: Double) async -> [Float] {
        let count = Int(seconds * mic.sampleRate)
        return await withCheckedContinuation { continuation in
            mic.pipeline.record(sampleCount: count) { samples in
                continuation.resume(returning: samples)
            }
        }
    }

    func apply(_ calibration: Calibration?) {
        self.calibration = calibration
        mic.pipeline.apply(calibration)
    }

    // MARK: Demonstrations

    /// True while the teacher is playing through the speaker. The ear
    /// judges nothing then, so the iPad never marks its own playing.
    private(set) var isDemonstrating = false
    /// Seconds since the current demo started (for lighting keys), via
    /// `demoStartedAt`.
    private(set) var demoStartedAt: Date?
    @ObservationIgnored private var demoSerial = 0

    /// Plays `notes` in the teacher's voice, in tune with the family piano.
    /// Returns when the sound has died away. The ear is deaf meanwhile and
    /// starts listening for `then` afterwards.
    func demo(_ notes: [DemoNote], then expected: Set<Int>) async {
        demoSerial += 1
        let serial = demoSerial
        mic.stopPlaying()
        mic.pipeline.expect([])
        isDemonstrating = true
        let a4 = calibration?.tuning.a4Hz ?? 440
        let rate = mic.sampleRate
        let samples = await Task.detached(priority: .userInitiated) {
            DemoVoice.render(notes, sampleRate: rate, a4Hz: a4)
        }.value
        guard serial == demoSerial else { return }
        demoStartedAt = Date()
        if mic.isRunning {
            await mic.play(samples)
        } else {
            // No microphone (permission refused): still show the keys.
            try? await Task.sleep(for: .seconds(Double(samples.count) / rate))
        }
        // Let the room go quiet before listening again.
        try? await Task.sleep(for: .milliseconds(250))
        guard serial == demoSerial else { return }
        isDemonstrating = false
        demoStartedAt = nil
        mic.pipeline.expect(expected)
    }

    /// Stops a demonstration early (leaving the screen, skipping).
    func cancelDemo() {
        demoSerial += 1
        mic.stopPlaying()
        isDemonstrating = false
        demoStartedAt = nil
    }

    // MARK: Internals

    private func start() async {
        guard !mic.isRunning else { return }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard allowed else { status = .needsPermission; return }
        guard holders > 0 else { return }   // the screen went away while we asked
        do {
            try mic.start()
            status = .running
            UIApplication.shared.isIdleTimerDisabled = true   // keep the screen awake during lessons
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func stop() {
        mic.stop()
        if case .running = status { status = .stopped }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func restartIfRunning() {
        guard mic.isRunning else { return }
        mic.stop()
        Task { await start() }
    }

    private func apply(_ update: EarUpdate) {
        if let f = update.frame { frame = f }
        // Anything heard during a demonstration is the iPad itself.
        if isDemonstrating { return }
        for v in update.verdicts {
            lastVerdict = v
            verdictSerial += 1
        }
        if !update.notes.isEmpty {
            recentNotes = Array((recentNotes + update.notes).suffix(24))
        }
    }

    /// Restart cleanly after phone calls, Siri, headphones and so on.
    private func observeAudioSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { note in
            let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                if typeValue == AVAudioSession.InterruptionType.began.rawValue {
                    self.mic.stop()
                    self.status = .stopped
                } else if self.holders > 0 {
                    Task { await self.start() }
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { note in
            // Only a real device change needs a restart; setting the category
            // when we start also posts this notification.
            let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonValue.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self.restartIfRunning() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { _ in
            MainActor.assumeIsolated { self.restartIfRunning() }
        })
    }
}
