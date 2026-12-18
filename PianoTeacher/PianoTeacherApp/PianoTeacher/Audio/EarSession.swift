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
    /// How loud the last correctly played note or chord got, and a counter
    /// that goes up with each new reading (watch it with onChange).
    private(set) var lastLoudness: PeakMeter.Reading?
    private(set) var loudnessSerial = 0
    private(set) var calibration: Calibration?
    /// Talking or singing the ear heard and ignored (EarLab shows the count;
    /// the ear chip shows a "talking" hint for a moment).
    private(set) var voicesIgnored = 0
    private(set) var lastVoiceAt: Date?

    /// Audio session mode (see `MicrophoneInput.useMeasurementMode`).
    var measurementMode: Bool {
        didSet {
            UserDefaults.standard.set(measurementMode, forKey: "measurementMode")
            mic.useMeasurementMode = measurementMode
            restartIfRunning()
        }
    }

    var sampleRate: Double { mic.sampleRate }
    /// Where voice buttons get their audio (see `VoiceCommands`).
    var voiceTap: VoiceTap { mic.voiceTap }
    var droppedSamples: Int { mic.pipeline.ring.droppedSamples }
    var config: EarConfig { mic.pipeline.config }

    @ObservationIgnored private let mic = MicrophoneInput()
    @ObservationIgnored private var holders = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    // A digital piano plugged in by USB or Bluetooth MIDI. While one is
    // connected its key presses are the truth and the microphone's guesses
    // are ignored (the mic still runs, for the watchdog and recordings).
    /// The keyboard's name, or nil when none is connected.
    private(set) var keyboardName: String?
    @ObservationIgnored private let keyboard = MIDIKeyboard()
    @ObservationIgnored private var keys = KeyboardChecker()
    @ObservationIgnored private var keyTicker: Task<Void, Never>?

    init() {
        measurementMode = UserDefaults.standard.object(forKey: "measurementMode") as? Bool ?? true
        mic.useMeasurementMode = measurementMode
        mic.pipeline.setUpdateHandler { [weak self] update in
            Task { @MainActor in self?.apply(update) }
        }
        observeAudioSession()
        keyboard.start(onNote: { [weak self] midi, velocity, time in
            Task { @MainActor in self?.keyPressed(midi, velocity: velocity, at: time) }
        }, onChange: { [weak self] name in
            Task { @MainActor in self?.keyboardChanged(name) }
        })
    }

    // MARK: MIDI keyboard

    private func keyboardChanged(_ name: String?) {
        keyboardName = name
        keyTicker?.cancel()
        keyTicker = nil
        guard name != nil else { return }
        keys.expect(isDemonstrating ? [] : (lastExpected ?? []))
        keyTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                self?.tickKeys()
            }
        }
    }

    private func keyPressed(_ midi: Int, velocity: Int, at time: TimeInterval) {
        guard holders > 0, !isDemonstrating else { return }
        let event = NoteEvent(midi: midi, onsetTime: time, confidence: 1, levelDB: KeyboardChecker.levelDB(velocity: velocity))
        recentNotes = Array((recentNotes + [event]).suffix(24))
        if keys.expected != (lastExpected ?? []) { keys.expect(lastExpected ?? []) }
        if let (verdict, loudness) = keys.noteOn(midi, velocity: velocity, at: time) {
            publish(verdict)
            lastLoudness = loudness
            loudnessSerial += 1
        }
    }

    private func tickKeys() {
        guard holders > 0, !isDemonstrating, let verdict = keys.tick(now: CACurrentMediaTime()) else { return }
        publish(verdict)
    }

    private func publish(_ verdict: Verdict) {
        lastVerdict = verdict
        verdictSerial += 1
    }

    // MARK: Listening

    func acquire() {
        holders += 1
        if holders == 1 { Task { await start() } }
    }

    /// Screens don't clear their expectation when they leave: in a navigation
    /// push the old screen's onDisappear runs *after* the new screen's onAppear,
    /// and clearing there would wipe out what the new screen is listening for.
    /// The last screen to let go clears it instead.
    func release() {
        holders = max(0, holders - 1)
        if holders == 0 {
            cancelDemo()
            expect([])
            stop()
        }
    }

    /// Notes the lesson expects next. Pass `[]` to judge nothing.
    func expect(_ notes: Set<Int>) {
        lastExpected = notes
        expectSerial += 1
        // During a demo the ear stays deaf; the demo's end applies this.
        if !isDemonstrating { mic.pipeline.expect(notes); keys.expect(notes) }
    }

    /// Records raw microphone samples (the microphone must be running).
    func record(seconds: Double) async -> [Float] {
        // No microphone (permission refused, failed to start): nothing will
        // ever arrive, so answer at once instead of waiting forever.
        guard mic.isRunning else { return [] }
        let count = Int(seconds * mic.sampleRate)
        return await withCheckedContinuation { continuation in
            mic.pipeline.record(sampleCount: count) { samples in
                continuation.resume(returning: samples)
            }
        }
    }

    /// Stops a `record(seconds:)` early; it returns what it has.
    func stopRecording() {
        mic.pipeline.finishRecording()
    }

    func apply(_ calibration: Calibration?) {
        self.calibration = calibration
        mic.pipeline.apply(calibration)
    }

    // MARK: Demonstrations

    /// True while the teacher is playing through the speaker. The ear
    /// judges nothing then, so the iPad never marks its own playing.
    private(set) var isDemonstrating = false
    /// True while the teacher plays something the kid should listen to and
    /// then copy (not chimes or applause).
    private(set) var listening = false
    /// Bumped when a listen-then-copy demo finishes: time for "Your turn!".
    private(set) var yourTurnSerial = 0
    /// Seconds since the current demo started (for lighting keys), via
    /// `demoStartedAt`.
    private(set) var demoStartedAt: Date?
    @ObservationIgnored private var demoSerial = 0
    /// Bumped by every `expect`, so a demo can tell whether a screen asked
    /// for something new while it played.
    @ObservationIgnored private var expectSerial = 0
    /// When the last analysis frame arrived (the watchdog's heartbeat).
    @ObservationIgnored private var lastFrameAt = Date()
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var lastExpected: Set<Int>?
    /// Length of the demo playing now, so the watchdog knows when one is stuck.
    @ObservationIgnored private var demoLength: Double = 0
    @ObservationIgnored private var lastRestartAttempt = Date.distantPast
    /// Seconds since sound last arrived from the microphone.
    var secondsSinceSound: Double { Date().timeIntervalSince(lastFrameAt) }
    /// How many times the watchdog had to restart the ear (shown in EarLab).
    private(set) var restarts = 0

    /// Plays `notes` in the teacher's voice, in tune with the family piano.
    /// Returns when the sound has died away. The ear is deaf meanwhile and
    /// starts listening for `then` afterwards.
    func demo(_ notes: [DemoNote], then expected: Set<Int>, listen: Bool = false) async {
        demoSerial += 1
        let serial = demoSerial
        mic.stopPlaying()
        mic.pipeline.expect([])
        // The ear is deaf while the iPad plays, but if the demo is cut short
        // (watchdog, route change) recovery must listen for what comes next.
        lastExpected = expected
        let expectAtStart = expectSerial
        isDemonstrating = true
        let a4 = calibration?.tuning.a4Hz ?? 440
        let rate = mic.sampleRate
        let samples = await Task.detached(priority: .userInitiated) {
            DemoVoice.render(notes, sampleRate: rate, a4Hz: a4)
        }.value
        guard serial == demoSerial else { return }
        demoStartedAt = Date()
        // "Listen, then copy me": the whole screen says so (see ListenCue).
        listening = listen
        let length = Double(samples.count) / rate
        demoLength = length
        if mic.isRunning && mic.engineIsRunning {
            // Never wait longer than the sound itself (plus a little): if the
            // audio stops mid-demo, the ear must not stay deaf.
            let mic = self.mic
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await mic.play(samples) }
                group.addTask { try? await Task.sleep(for: .seconds(length + 0.6)) }
                await group.next()
                // Stop the player so its own wait ends too: the task group
                // can't return until every child has.
                mic.stopPlaying()
                group.cancelAll()
            }
        } else {
            // No microphone (permission refused): still show the keys.
            try? await Task.sleep(for: .seconds(length))
        }
        // Let the room go quiet before listening again.
        try? await Task.sleep(for: .milliseconds(250))
        guard serial == demoSerial else { return }
        isDemonstrating = false
        if listening { yourTurnSerial += 1 }
        listening = false
        demoStartedAt = nil
        // A screen that arrived during the demo wins over the demo's `then`.
        expect(expectSerial == expectAtStart ? expected : (lastExpected ?? []))
    }

    /// Plays a burst of applause (the mock-recital audience). The ear is
    /// deaf meanwhile, like during a demo, so the clapping is never heard as
    /// notes.
    func applause() async {
        demoSerial += 1
        let serial = demoSerial
        mic.stopPlaying()
        mic.pipeline.expect([])
        lastExpected = []
        isDemonstrating = true
        let rate = mic.sampleRate
        let samples = await Task.detached(priority: .userInitiated) { Applause.render(sampleRate: rate) }.value
        guard serial == demoSerial else { return }
        demoStartedAt = Date()
        let length = Double(samples.count) / rate
        demoLength = length
        if mic.isRunning && mic.engineIsRunning {
            let mic = self.mic
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await mic.play(samples) }
                group.addTask { try? await Task.sleep(for: .seconds(length + 0.6)) }
                await group.next()
                // Stop the player so its own wait ends too: the task group
                // can't return until every child has.
                mic.stopPlaying()
                group.cancelAll()
            }
        }
        guard serial == demoSerial else { return }
        isDemonstrating = false
        listening = false
        demoStartedAt = nil
        // Listen for whatever was asked for while the audience clapped.
        mic.pipeline.expect(lastExpected ?? [])
    }

    /// Stops a demonstration early (leaving the screen, skipping).
    func cancelDemo() {
        let wasDemo = isDemonstrating
        demoSerial += 1
        mic.stopPlaying()
        isDemonstrating = false
        listening = false
        demoStartedAt = nil
        // Back to listening for what the screen wants now.
        if wasDemo { mic.pipeline.expect(lastExpected ?? []) }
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
            lastFrameAt = Date()
            startWatchdog()
            UIApplication.shared.isIdleTimerDisabled = true   // keep the screen awake during lessons
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func stop() {
        watchdog?.cancel()
        watchdog = nil
        mic.stop()
        if case .running = status { status = .stopped }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Checks twice a second that sound is still arriving. If it is not
    /// (the system stopped the engine, a route change, a stalled tap), it
    /// restarts the ear and clears any demo that was waiting on it.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                guard self.holders > 0 else { continue }
                // Stopped by an interruption that never sent "ended" (another
                // app in Split View took the audio), or a failed restart: try
                // again every few seconds while a screen still wants the ear.
                if self.status != .running {
                    if case .needsPermission = self.status { continue }
                    if !self.mic.isRunning, Date().timeIntervalSince(self.lastRestartAttempt) > 4 {
                        self.lastRestartAttempt = Date()
                        self.recover()
                    }
                    continue
                }
                let stale = Date().timeIntervalSince(self.lastFrameAt) > 1.2
                // At most one restart every 2 s, so a route change can't loop.
                if (stale || !self.mic.engineIsRunning), Date().timeIntervalSince(self.lastRestartAttempt) > 2 {
                    self.lastRestartAttempt = Date()
                    self.recover()
                }
                // A demo that outlives its own sound has got stuck: let go of it
                // and listen for what the lesson expects next.
                if self.isDemonstrating, let started = self.demoStartedAt,
                   Date().timeIntervalSince(started) > self.demoLength + 5 {
                    self.cancelDemo()
                    self.expect(self.lastExpected ?? [])
                }
            }
        }
    }

    /// Restart the microphone, keeping what the lesson expects.
    private func recover() {
        restarts += 1
        let wasDemo = isDemonstrating
        mic.stop()
        if wasDemo { cancelDemo() }
        lastFrameAt = Date()
        Task {
            await start()
            // `start` resets the checker; ask for the same notes again.
            if let expected = lastExpected { mic.pipeline.expect(expected) }
        }
    }

    private func restartIfRunning() {
        guard mic.isRunning else { return }
        mic.stop()
        Task { await start() }
    }

    private func apply(_ update: EarUpdate) {
        if let f = update.frame { frame = f; lastFrameAt = Date() }
        if update.voices > 0, !isDemonstrating {
            voicesIgnored += update.voices
            lastVoiceAt = Date()
        }
        // Anything heard during a demonstration is the iPad itself.
        if isDemonstrating { return }
        // A MIDI keyboard knows exactly what was played; ignore the mic's guesses.
        if keyboardName != nil { return }
        for v in update.verdicts {
            lastVerdict = v
            verdictSerial += 1
        }
        if !update.notes.isEmpty {
            recentNotes = Array((recentNotes + update.notes).suffix(24))
        }
        for reading in update.loudness {
            lastLoudness = reading
            loudnessSerial += 1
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
        // The engine stops itself when the hardware setup changes (common
        // now that the app plays through the speaker too).
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: mic.audioEngine, queue: .main) { _ in
            MainActor.assumeIsolated {
                if self.holders > 0 { self.recover() }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if self.holders > 0, !self.mic.engineIsRunning { self.recover() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { _ in
            MainActor.assumeIsolated {
                if self.holders > 0 { self.recover() }
            }
        })
    }
}
