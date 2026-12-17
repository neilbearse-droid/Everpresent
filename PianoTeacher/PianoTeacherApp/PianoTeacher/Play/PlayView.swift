import PianoEar
import PianoLessons
import QuartzCore
import SwiftData
import SwiftUI

/// Play mode (timed): the notes scroll towards a hit line at a set tempo,
/// and each one is judged on time, early, late or missed. Right notes count
/// for most of the gap to their neighbours (see `PlayTiming`), and the kid
/// is told when they are rushing or dragging.
/// One bar of count-in first. Visual metronome only: the iPad stays silent
/// so its speaker cannot leak into the microphone.
struct PlayView: View {
    let lesson: Lesson
    let tempoPercent: Int
    /// A mock recital: starts with a bow, hides the helpers, ends with applause.
    var performance = false

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showHelpers") private var showHelpers = true
    @AppStorage("victoryChimes") private var chimes = true
    /// Measured by the timing check (Grown-ups). Seconds from a key being
    /// struck, as the kid sees the beat, to the onset the ear reports.
    @AppStorage("latencyOffset") private var latency = 0.03

    @State private var session: PlayModeSession
    /// Host time (seconds, same clock as verdict onsets) when the count-in began.
    @State private var songStart: Double?
    @State private var feedback: (text: String, colour: Color, serial: Int) = ("", .primary, 0)
    @State private var heardWrong: Set<Int> = []
    @State private var finishTask: Task<Void, Never>?
    @State private var showFinish = false
    private let layout: ScoreLayout

    /// How long after a note's window closes to wait for the ear's verdict
    /// before calling it missed. Verdicts land about 50–100 ms after the strike.
    /// Kept short so a skipped note frees the ear for the next one in time.
    private let decisionGrace = 0.12

    init(lesson: Lesson, tempoPercent: Int, performance: Bool = false) {
        self.lesson = lesson
        self.tempoPercent = tempoPercent
        self.performance = performance
        _session = State(initialValue: PlayModeSession(lesson: lesson, tempoScale: Double(tempoPercent) / 100))
        layout = ScoreLayout(lesson: lesson)
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            MicStatusBanner()

            TimelineView(.animation(paused: songStart == nil || showFinish)) { context in
                let t = songTime(at: context.date)
                let beat = session.beat(at: t)
                VStack(spacing: 14) {
                    ScoreView(layout: layout, states: eventStates, playheadBeat: beat)
                        .scorePaper()
                        .frame(maxHeight: .infinity)
                    MetronomeView(beat: beat, beatsPerBar: Int(lesson.beatsPerBar), running: songStart != nil)
                        .frame(height: 44)
                }
            }

            ZStack {
                if !feedback.text.isEmpty {
                    FeedbackPill(text: feedback.text, tint: feedback.colour == .primary ? nil : feedback.colour)
                        .id(feedback.serial)
                        .transition(.scale(scale: 1.25).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.3, bounce: 0.4), value: feedback.serial)
            .frame(height: 64)

            if performance {
                AudienceRow(phase: songStart == nil ? .waiting : .listening, excitement: session.count(.onTime), size: 78)
                    .opacity(showFinish ? 0 : 1)
            } else if showHelpers {
                PianoKeyboardView(range: keyboardRange, expected: session.expected, correct: [], wrong: heardWrong, showNames: true)
                    .frame(height: 112)
                    .keyboardTray()
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .screenBackground(player.tint)
        .navigationTitle(performance ? "Mock recital: \(lesson.title)" : "\(lesson.title) · \(tempoPercent)%")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Toggle("Helpers", isOn: $showHelpers).fixedSize()
                Button("Start over", systemImage: "arrow.counterclockwise") { restart() }
            }
        }
        .overlay {
            if songStart == nil && !showFinish && performance {
                StageIntro(tempoPercent: tempoPercent, ready: ear.status == .running) { start() }
                    .transition(.scale.combined(with: .opacity))
            } else if songStart == nil && !showFinish {
                Button { start() } label: {
                    Label("Start", systemImage: "play.fill")
                        .font(.display(36))
                        .padding(.horizontal, 30).padding(.vertical, 12)
                }
                .glassButton(prominent: true, tint: player.tint)
                .controlSize(.extraLarge)
                .disabled(ear.status != .running)
                .voiceButton("Start", enabled: ear.status == .running) { start() }
                .transition(.scale.combined(with: .opacity))
            }
            if showFinish {
                PlayFinishOverlay(session: session, tempoPercent: tempoPercent, performance: performance,
                                  playAgain: restart, done: { dismiss() })
                    .task {
                        // The audience claps (unless a grown-up turned sounds off).
                        if performance && chimes { await ear.applause() }
                    }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: showFinish)
        .onAppear {
            ear.acquire()
            ear.expect([])
        }
        .onDisappear {
            ear.release()
        }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
        // Passed notes become misses, checked 50 times a second.
        .task(id: songStart) {
            while !Task.isCancelled, songStart != nil, !showFinish {
                tick()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        .countsAsPractice("play")
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(spacing: 10) {
            if lesson.id.hasPrefix(Duets.prefix), let partner = player.partner { DuetLegend(partner: partner) }
            playHeader
        }
    }

    private var playHeader: some View {
        HStack(spacing: 14) {
            GlassProgress(value: Double(session.next) / Double(max(1, session.steps.count)), tint: player.tint)
            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    counter(session.count(.onTime), "checkmark.circle.fill", .green)
                    counter(session.count(.early) + session.count(.late), "clock.fill", .yellow)
                    counter(session.count(.missed), "xmark.circle.fill", .red)
                }
            }
        }
        .padding(.top, 8)
    }

    private func counter(_ n: Int, _ symbol: String, _ colour: Color) -> some View {
        Label("\(n)", systemImage: symbol)
            .font(.headline.monospacedDigit())
            .foregroundStyle(colour)
            .contentTransition(.numericText())
            .animation(.snappy, value: n)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glassCapsule()
    }

    private var eventStates: [Int: EventState] {
        var out: [Int: EventState] = [:]
        for (i, step) in session.steps.enumerated() {
            let state: EventState
            switch session.judgements[i] {
            case .onTime?: state = .done
            case .early?, .late?: state = .near
            case .missed?: state = .missed
            case nil: state = i == session.next ? (heardWrong.isEmpty ? .current : .wrong) : .upcoming
            }
            for e in step.eventIndexes { out[e] = state }
        }
        return out
    }

    private var keyboardRange: ClosedRange<Int> {
        let notes = lesson.events.flatMap(\.notes)
        var lo = (notes.min() ?? 60) - 4
        var hi = (notes.max() ?? 72) + 4
        if hi - lo < 24 { let pad = (24 - (hi - lo)) / 2; lo -= pad; hi += pad }
        while Piano.isBlack(lo) { lo -= 1 }
        while Piano.isBlack(hi) { hi += 1 }
        return lo...hi
    }

    // MARK: - Clock

    /// Song time for a wall-clock date (TimelineView hands out dates).
    private func songTime(at date: Date) -> Double {
        guard let songStart else { return 0 }      // waiting at the start of the count-in
        let hostNow = CACurrentMediaTime() + date.timeIntervalSinceNow
        return hostNow - songStart
    }

    private var hostNow: Double { CACurrentMediaTime() }

    // MARK: - Flow

    private func start() {
        session = PlayModeSession(lesson: lesson, tempoScale: Double(tempoPercent) / 100)
        heardWrong = []
        feedback = ("", .primary, feedback.serial + 1)
        songStart = hostNow + 0.3
        ear.expect(session.expected)
    }

    private func restart() {
        finishTask?.cancel()
        ear.cancelDemo()
        showFinish = false
        songStart = nil
        session = PlayModeSession(lesson: lesson, tempoScale: Double(tempoPercent) / 100)
        heardWrong = []
        feedback = ("", .primary, feedback.serial + 1)
        ear.expect([])
    }

    private func handle(_ verdict: Verdict?) {
        guard let verdict, let songStart, !session.isFinished else { return }
        let onset = verdict.onsetTime - songStart - latency
        switch session.handle(verdict, onset: onset) {
        case .judged(_, let judgement):
            heardWrong = []
            switch (judgement, session.drift) {
            case (.early, .rushing): show(text: "Slow down, follow the blue line 🐢", colour: .yellow)
            case (.late, .dragging): show(text: "Catch up with the line! 🏃", colour: .orange)
            default: show(judgement)
            }
            ear.expect(session.expected)
            if session.isFinished { finish() }
        case .tooEarly:
            show(text: "Wait for it…", colour: .secondary)
            ear.expect(session.expected)
        case .wrong(let heard):
            heardWrong = heard
            ear.expect(session.expected)
        case .ignored:
            break
        }
    }

    private func tick() {
        guard let songStart, !session.isFinished else { return }
        let now = hostNow - songStart - latency - decisionGrace
        if !session.tick(now).isEmpty {
            heardWrong = []
            show(.missed)
            ear.expect(session.expected)
            if session.isFinished { finish() }
        }
    }

    private func show(_ j: Judgement) {
        switch j {
        case .onTime: show(text: ["On time!", "Nice!", "Spot on!"].randomElement()!, colour: .green)
        case .early: show(text: "A bit early", colour: .yellow)
        case .late: show(text: "A bit late", colour: .yellow)
        case .missed: show(text: "Missed", colour: .red.opacity(0.7))
        }
    }

    private func show(text: String, colour: Color) {
        feedback = (text, colour, feedback.serial + 1)
    }

    private func finish() {
        ear.expect([])
        save()
        finishTask?.cancel()
        finishTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }   // "Start over" got there first
            showFinish = true
        }
    }

    private func save() {
        let seconds = songStart.map { hostNow - $0 } ?? session.duration
        let result = LessonResult(lessonID: lesson.id, playedAt: Date(), stars: session.stars,
                                  accuracy: session.score, wrongAttempts: session.wrongNotes, seconds: seconds,
                                  profileID: player.currentID, mode: performance ? "recital" : "play",
                                  tempoPercent: tempoPercent)
        // Missed notes, for Fix-it missions.
        let missed = session.steps.indices.filter { session.judgements[$0] == .missed }
        result.slips = FixIt.encode(missed.compactMap { FixIt.locate(lesson, beat: session.steps[$0].beat) })
        if !lesson.id.hasPrefix(Duets.prefix) { SkillStore.append(SkillCoach.attempts(session), for: player.currentID) }
        if lesson.id.hasPrefix(Duets.prefix), let partner = player.partner {
            DuetResults.save(result, partner: partner, me: player.name, in: modelContext)
        }
        modelContext.insert(result)
        try? modelContext.save()
    }
}

/// Beat dots: the current beat of the bar lights up. During the count-in
/// a big number counts the kid in.
struct MetronomeView: View {
    let beat: Double
    let beatsPerBar: Int
    let running: Bool

    var body: some View {
        let whole = Int(beat.rounded(.down))
        let inBar = ((whole % beatsPerBar) + beatsPerBar) % beatsPerBar
        let pulse = running ? max(0, 1 - (beat - Double(whole)) * 3) : 0   // bright on the beat, fading
        HStack(spacing: 18) {
            if running && beat < 0 {
                Text("\(inBar + 1)")
                    .font(.display(34))
                    .foregroundStyle(.blue)
                    .contentTransition(.numericText(countsDown: false))
                    .frame(width: 44)
            }
            ForEach(0..<beatsPerBar, id: \.self) { i in
                let on = i == inBar && running
                Circle()
                    .fill(on ? AnyShapeStyle(LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom).opacity(0.35 + 0.65 * pulse))
                             : AnyShapeStyle(Color.primary.opacity(0.10)))
                    .frame(width: i == 0 ? 24 : 18, height: i == 0 ? 24 : 18)
                    .shadow(color: on ? .blue.opacity(0.7 * pulse) : .clear, radius: 10)
                    .scaleEffect(on ? 1 + 0.4 * pulse : 1)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 10)
        .glassCapsule()
        .accessibilityHidden(true)
    }
}

private struct PlayFinishOverlay: View {
    let session: PlayModeSession
    let tempoPercent: Int
    var performance = false
    let playAgain: () -> Void
    let done: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea()
            VStack(spacing: 22) {
                if performance {
                    AudienceRow(phase: .finale, size: 96)
                }
                Text(title).font(.display(48))
                StarsView(count: session.stars, size: 58, animated: true)
                Text("Score \(Int((session.score * 100).rounded()))% at \(tempoPercent)% speed")
                    .font(.title2).foregroundStyle(.secondary)
                GlassGroup(spacing: 14) {
                    HStack(spacing: 14) {
                        stat("On time", session.count(.onTime), .green)
                        stat("Early", session.count(.early), .yellow)
                        stat("Late", session.count(.late), .orange)
                        stat("Missed", session.count(.missed), .red)
                    }
                }
                if let tip {
                    Label(tip, systemImage: "lightbulb.fill")
                        .font(.headline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 16) {
                    Button("Play again", systemImage: "arrow.counterclockwise", action: playAgain).glassButton()
                        .voiceButton("Play again", action: playAgain)
                    Button("Done", systemImage: "checkmark", action: done).glassButton(prominent: true, tint: .green)
                        .voiceButton("Done", action: done)
                }
                .controlSize(.extraLarge)
                .font(.title3.bold())
            }
            .padding(48)
            .glassPanel(cornerRadius: 44)
            ConfettiBurst(trigger: session.stars == 3 || performance ? 1 : 0)
        }
    }

    /// One timing tip, the most useful first.
    private var tip: String? {
        if performance {
            return session.stars >= 2 ? "Take a bow! That counts as a good mock recital."
                : "You kept going to the end, and that's what performers do. Try once more tomorrow."
        }
        switch session.overallDrift {
        case .rushing: return "You knew every note, you just sped up. Let the blue line lead, and play when a note touches it."
        case .dragging: return "You were a little behind the line. Try 75% speed until it feels easy."
        case .steady:
            return session.stars < 3 && tempoPercent > 50 ? "Try it slower first, then speed up." : nil
        }
    }

    private var title: String {
        if performance { return session.stars >= 2 ? "Bravo!" : "You did it!" }
        return switch session.stars {
        case 3: "Perfect timing!"
        case 2: "Great playing!"
        case 1: "Good effort!"
        default: "Keep practising!"
        }
    }

    private func stat(_ label: String, _ value: Int, _ colour: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.display(34)).foregroundStyle(colour)
            Text(label).font(.headline).foregroundStyle(.secondary)
        }
        .frame(width: 96).padding(.vertical, 12)
        .glassPanel(cornerRadius: 22, tint: colour.opacity(0.25))
    }
}

/// Before a mock recital: walk on, bow, sit, breathe, then begin. Practising
/// the whole routine makes the real stage feel familiar.
private struct StageIntro: View {
    let tempoPercent: Int
    let ready: Bool
    let begin: () -> Void
    @Environment(PlayerState.self) private var player
    @State private var step = 0

    private let steps: [(String, String)] = [
        ("figure.stand", "Stand beside the piano and smile at your audience."),
        ("hands.and.sparkles.fill", "Take a bow. 🙇"),
        ("chair.fill", "Sit down, check your hand position."),
        ("wind", "One slow breath in… and out."),
    ]

    var body: some View {
        VStack(spacing: 22) {
            Text("Mock recital").font(.display(44))
            Text("Play all the way through. If you slip, keep going!\(tempoPercent < 100 ? " (\(tempoPercent)% speed)" : "")")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Pip, Roo and Clyde have taken their seats. 🎟️").font(.headline).foregroundStyle(.secondary)
                    ForEach(steps.indices, id: \.self) { i in
                        Label(steps[i].1, systemImage: steps[i].0)
                            .font(.title3.weight(i == step ? .bold : .regular))
                            .opacity(i <= step ? 1 : 0.35)
                    }
                }
            }
            if step < steps.count - 1 {
                Button("Next", systemImage: "arrow.right") { withAnimation(.snappy) { step += 1 } }
                    .glassButton().controlSize(.extraLarge).font(.title3.bold())
                    .voiceButton("Next") { withAnimation(.snappy) { step += 1 } }
            } else {
                Button { begin() } label: {
                    Label("I'm ready", systemImage: "play.fill").font(.display(30))
                        .padding(.horizontal, 24).padding(.vertical, 8)
                }
                .glassButton(prominent: true, tint: player.tint)
                .controlSize(.extraLarge)
                .disabled(!ready)
                .voiceButton("I'm ready", enabled: ready) { begin() }
            }
        }
        .padding(44)
        .glassPanel(cornerRadius: 44)
        .padding(40)
    }
}
