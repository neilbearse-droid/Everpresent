import PianoEar
import PianoLessons
import QuartzCore
import SwiftData
import SwiftUI

/// Play mode (timed): the notes scroll towards a hit line at a set tempo,
/// and each one is judged on time, early, late or missed (within 150 ms).
/// One bar of count-in first. Visual metronome only: the iPad stays silent
/// so its speaker cannot leak into the microphone.
struct PlayView: View {
    let lesson: Lesson
    let tempoPercent: Int

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showHelpers") private var showHelpers = true
    /// Measured by the timing check (Grown-ups). Seconds from a key being
    /// struck, as the kid sees the beat, to the onset the ear reports.
    @AppStorage("latencyOffset") private var latency = 0.03

    @State private var session: PlayModeSession
    /// Host time (seconds, same clock as verdict onsets) when the count-in began.
    @State private var songStart: Double?
    @State private var feedback: (text: String, colour: Color, serial: Int) = ("", .primary, 0)
    @State private var heardWrong: Set<Int> = []
    @State private var showFinish = false
    private let layout: ScoreLayout

    /// How long after a note's window closes to wait for the ear's verdict
    /// before calling it missed. Verdicts land about 50–100 ms after the strike.
    private let decisionGrace = 0.25

    init(lesson: Lesson, tempoPercent: Int) {
        self.lesson = lesson
        self.tempoPercent = tempoPercent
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
                VStack(spacing: 10) {
                    ScoreView(layout: layout, states: eventStates, playheadBeat: beat)
                        .frame(maxHeight: .infinity)
                    MetronomeView(beat: beat, beatsPerBar: Int(lesson.beatsPerBar), running: songStart != nil)
                        .frame(height: 44)
                }
            }

            Text(feedback.text)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .foregroundStyle(feedback.colour)
                .id(feedback.serial)
                .transition(.scale(scale: 1.3).combined(with: .opacity))
                .animation(.spring(duration: 0.25), value: feedback.serial)
                .frame(height: 40)

            if showHelpers {
                PianoKeyboardView(range: keyboardRange, expected: session.expected, correct: [], wrong: heardWrong, showNames: true)
                    .frame(height: 120)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .navigationTitle("\(lesson.title) · \(tempoPercent)%")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Toggle("Helpers", isOn: $showHelpers).fixedSize()
                Button("Start over", systemImage: "arrow.counterclockwise") { restart() }
            }
        }
        .overlay {
            if songStart == nil && !showFinish {
                Button { start() } label: {
                    Label("Start", systemImage: "play.fill")
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .padding(.horizontal, 36).padding(.vertical, 18)
                }
                .buttonStyle(.borderedProminent)
                .disabled(ear.status != .running)
            }
            if showFinish {
                PlayFinishOverlay(session: session, tempoPercent: tempoPercent, playAgain: restart, done: { dismiss() })
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: showFinish)
        .onAppear {
            ear.acquire()
            ear.expect([])
        }
        .onDisappear {
            ear.expect([])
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
        HStack(spacing: 18) {
            ProgressView(value: Double(session.next), total: Double(max(1, session.steps.count))).tint(.green)
            Label("\(session.count(.onTime))", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Label("\(session.count(.early) + session.count(.late))", systemImage: "clock.fill").foregroundStyle(.yellow)
            Label("\(session.count(.missed))", systemImage: "xmark.circle.fill").foregroundStyle(.red.opacity(0.7))
        }
        .font(.headline.monospacedDigit())
        .padding(.top, 8)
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
            show(judgement)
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
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            showFinish = true
        }
    }

    private func save() {
        let seconds = songStart.map { hostNow - $0 } ?? session.duration
        modelContext.insert(LessonResult(lessonID: lesson.id, playedAt: Date(), stars: session.stars,
                                         accuracy: session.score, wrongAttempts: session.wrongNotes, seconds: seconds,
                                         profileID: player.currentID, mode: "play", tempoPercent: tempoPercent))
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
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundStyle(.blue)
                    .frame(width: 44)
            }
            ForEach(0..<beatsPerBar, id: \.self) { i in
                Circle()
                    .fill(i == inBar && running ? Color.blue.opacity(0.35 + 0.65 * pulse) : Color.gray.opacity(0.25))
                    .frame(width: i == 0 ? 26 : 20, height: i == 0 ? 26 : 20)
                    .scaleEffect(i == inBar && running ? 1 + 0.35 * pulse : 1)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct PlayFinishOverlay: View {
    let session: PlayModeSession
    let tempoPercent: Int
    let playAgain: () -> Void
    let done: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 20) {
                Text(title).font(.system(size: 44, weight: .heavy, design: .rounded))
                StarsView(count: session.stars, size: 54)
                Text("Score \(Int((session.score * 100).rounded()))% at \(tempoPercent)% speed")
                    .font(.title2).foregroundStyle(.secondary)
                HStack(spacing: 28) {
                    stat("On time", session.count(.onTime), .green)
                    stat("Early", session.count(.early), .yellow)
                    stat("Late", session.count(.late), .yellow)
                    stat("Missed", session.count(.missed), .red)
                }
                if session.stars < 3 && tempoPercent > 50 {
                    Text("Tip: try it slower first, then speed up.").font(.headline).foregroundStyle(.secondary)
                }
                HStack(spacing: 16) {
                    Button("Play again", systemImage: "arrow.counterclockwise", action: playAgain).buttonStyle(.bordered)
                    Button("Done", systemImage: "checkmark", action: done).buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .font(.title3.bold())
            }
            .padding(40)
            .background(RoundedRectangle(cornerRadius: 32).fill(Color(uiColor: .systemBackground)))
            .shadow(radius: 20)
        }
    }

    private var title: String {
        switch session.stars {
        case 3: "Perfect timing!"
        case 2: "Great playing!"
        case 1: "Good effort!"
        default: "Keep practising!"
        }
    }

    private func stat(_ label: String, _ value: Int, _ colour: Color) -> some View {
        VStack {
            Text("\(value)").font(.system(size: 34, weight: .heavy, design: .rounded)).foregroundStyle(colour)
            Text(label).font(.headline).foregroundStyle(.secondary)
        }
    }
}
