import SwiftUI
import PianoEar
import PianoLessons

/// "Where should we start?" A new player picks brand new, or takes the
/// skills check: a ladder of short "play me this" rungs, climbed until one
/// beats them twice. They start at the first unit they didn't prove.
struct PlacementView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Environment(EarSession.self) private var ear

    /// Smoke tests: jump straight to a rung, or to the result.
    static var sampleRung: Int?
    static var samplePassed: Int?

    enum Phase: Equatable { case choose, checking, result }

    @State private var phase: Phase = .choose
    @State private var rung = 0
    @State private var attempt = 1
    @State private var session = WaitModeSession(lesson: Placement.checkpoints[0].lesson)
    @State private var started = Date()
    @State private var stepTimes: [Double] = []
    @State private var heardWrong: Set<Int> = []
    @State private var passed = 0
    @State private var line = ""
    @State private var mood: Pip.Mood = .talking
    @State private var timer: Task<Void, Never>?
    @State private var cheer = 0

    private var checkpoint: Placement.Checkpoint { Placement.checkpoints[rung] }

    var body: some View {
        Group {
            switch phase {
            case .choose: choose
            case .checking: checking
            case .result: result
            }
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Where should we start?")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { ConfettiBurst(trigger: cheer) }
        .onAppear {
            ear.acquire()
            if let n = Self.samplePassed { passed = n; phase = .result; mood = .cheering; line = resultLine }
            else if let r = Self.sampleRung { begin(at: r) }
        }
        .onDisappear {
            // Stop the ladder for good: a pending rung mustn't take over the next screen's ear.
            timer?.cancel()
            if phase == .checking { phase = .result }
            ear.release()
        }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
        .countsAsPractice("placement")
    }

    // MARK: Choosing

    private var choose: some View {
        VStack(spacing: 28) {
            HStack(spacing: 20) {
                Pip(mood: .talking, size: 130)
                SpeechBubble(text: "Hi\(player.name.map { ", \($0)" } ?? "")! Before we start, tell me: have you played piano before?")
                    .font(.title2)
                Spacer()
            }
            HStack(spacing: 24) {
                bigChoice(emoji: "🌱", title: "I'm brand new", detail: "Start at the very beginning: finding the keys, one finger at a time.",
                          voice: "I'm brand new", tint: .green) { saveAndGo(Placement.beginner()) }
                bigChoice(emoji: "🎯", title: "I can play a bit", detail: "Take a 3-minute skills check. Play what you see and I'll find your starting point.",
                          voice: "Skills check", tint: .blue) { begin(at: 0) }
            }
            .frame(maxHeight: 320)
            Text("You can always redo the skills check later from Grown-ups, or unlock every lesson there.")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func bigChoice(emoji: String, title: String, detail: String, voice: String, tint: Color,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Text(emoji).font(.system(size: 64))
                Text(title).font(.display(34, weight: .bold))
                Text(detail).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .glassPanel(cornerRadius: 32, tint: tint.opacity(0.25), interactive: true)
        }
        .buttonStyle(.plain)
        .voiceButton(voice, action: action)
    }

    // MARK: Checking

    private var checking: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                Pip(mood: mood, size: 96)
                SpeechBubble(text: line).font(.title3)
                Spacer()
                EarIndicator()
            }
            GlassProgress(value: Double(rung) / Double(Placement.checkpoints.count), tint: player.tint,
                          trailing: "\(checkpoint.skill)")
            MicStatusBanner()
            ScoreView(layout: ScoreLayout(lesson: checkpoint.lesson), states: states,
                      focusEvent: session.currentStep?.eventIndexes.first)
                .scorePaper()
                .frame(maxHeight: .infinity)
                .id("\(rung)-\(attempt)")
            HStack(spacing: 14) {
                if attempt == 2 { Label("Second try", systemImage: "arrow.counterclockwise").font(.headline).foregroundStyle(.secondary) }
                Spacer()
                Button("I don't know this one yet", systemImage: "hand.raised") { stop() }
                    .glassButton()
                    .voiceButton("I don't know this one") { stop() }
            }
        }
    }

    private var states: [Int: EventState] {
        var out: [Int: EventState] = [:]
        for (i, step) in session.steps.enumerated() {
            let state: EventState
            if session.isFinished || i < session.current { state = .done }
            else if i == session.current { state = heardWrong.isEmpty ? .current : .wrong }
            else { continue }
            for e in step.eventIndexes { out[e] = state }
        }
        return out
    }

    private func begin(at index: Int) {
        rung = index
        passed = index
        attempt = 1
        phase = .checking
        startRung(intro: index == 0
                  ? "Let's see what you can do! No helpers: reading the music is part of it. \(Placement.checkpoints[0].ask)"
                  : Placement.checkpoints[index].ask)
    }

    private func startRung(intro: String) {
        session = WaitModeSession(lesson: checkpoint.lesson)
        started = Date()
        stepTimes = []
        heardWrong = []
        line = intro
        mood = .listening
        ear.expect(session.expected)
        timer?.cancel()
        let limit = Placement.timeLimit(checkpoint)
        let (r, a) = (rung, attempt)
        timer = Task {
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled, rung == r, attempt == a, phase == .checking else { return }
            judge(finished: false)
        }
    }

    private func handle(_ verdict: Verdict?) {
        guard phase == .checking, let verdict, !session.isFinished else { return }
        switch session.handle(verdict) {
        case .advanced:
            stepTimes.append(Date().timeIntervalSince(started))
            heardWrong = []
            ear.expect(session.expected)
        case .finished:
            stepTimes.append(Date().timeIntervalSince(started))
            heardWrong = []
            ear.expect([])
            judge(finished: true)
        case .tryAgain(let heard):
            heardWrong = heard
            ear.expect(session.expected)
        case .ignored:
            break
        }
    }

    private func judge(finished: Bool) {
        timer?.cancel()
        let a = Placement.Attempt(finished: finished, wrongAttempts: session.wrongAttempts,
                                  seconds: Date().timeIntervalSince(started), stepTimes: stepTimes)
        if Placement.passes(checkpoint, a) {
            passed = rung + 1
            mood = .cheering
            if rung + 1 >= Placement.checkpoints.count { return finish() }
            let next = rung + 1
            line = "\(praise.randomElement()!) \(Placement.checkpoints[next].ask)"
            timer = Task {
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled, phase == .checking else { return }
                rung = next
                attempt = 1
                startRung(intro: line)
            }
        } else if attempt == 1 {
            attempt = 2
            mood = .thinking
            let why = !finished ? "Take your time." : (checkpoint.rhythmic && a.wrongAttempts == 0
                ? "Make the long notes long and the short notes short."
                : "Watch for each note on the staff.")
            startRung(intro: "Let's try that one once more. \(why)")
        } else {
            finish()
        }
    }

    private let praise = ["Nice!", "Got it!", "Easy for you!", "Great reading!", "Smooth!"]

    private func stop() {
        timer?.cancel()
        finish()
    }

    private func finish() {
        ear.expect([])
        phase = .result
        mood = .cheering
        line = resultLine
        if passed > 0 { cheer += 1 }
    }

    // MARK: Result

    private var placement: Placement.Result { Placement.result(passed: passed) }

    private var resultLine: String {
        let r = Placement.result(passed: passed)
        if passed == 0 { return "No problem at all! We'll start right at the beginning and build up fast." }
        if passed >= Placement.checkpoints.count { return "Wow, you know a lot! You can start at \(r.unit?.title ?? "the top")." }
        return "You already know \(passed) of my \(Placement.checkpoints.count) skills! Let's start at \(r.unit?.title ?? "the next unit")."
    }

    private var result: some View {
        let r = placement
        return VStack(spacing: 22) {
            HStack(spacing: 20) {
                Pip(mood: .cheering, size: 130)
                SpeechBubble(text: line).font(.title2)
                Spacer()
            }
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Skills").font(.title2.bold())
                    ForEach(Array(Placement.checkpoints.enumerated()), id: \.element.id) { i, cp in
                        HStack(spacing: 10) {
                            Image(systemName: i < passed ? "checkmark.circle.fill" : (i == passed ? "arrow.right.circle.fill" : "circle"))
                                .foregroundStyle(i < passed ? .green : (i == passed ? .orange : .secondary))
                            Text(cp.skill).foregroundStyle(i <= passed ? .primary : .secondary)
                        }
                        .font(.headline)
                    }
                }
                .padding(22)
                .frame(maxWidth: 380, alignment: .leading)
                .glassPanel(cornerRadius: 28)

                VStack(alignment: .leading, spacing: 14) {
                    Text("YOUR STARTING POINT").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(r.unit?.title ?? "The beginning").font(.display(44, weight: .bold))
                    let stage = r.unit?.stage ?? ""
                    Text(stage == r.level.name || stage.isEmpty ? r.level.name : "\(stage) · \(r.level.name)")
                        .font(.title3).foregroundStyle(.secondary)
                    if !r.skipped.isEmpty {
                        Text("The \(r.skipped.count) lessons before it are open, so you can go back to any of them.")
                            .font(.body).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Start here", systemImage: "play.fill") { saveAndGo(r) }
                        .font(.title2.bold())
                        .glassButton(prominent: true, tint: .green)
                        .voiceButton("Start here") { saveAndGo(r) }
                    if passed > 0 {
                        Button("Start from the beginning instead") { saveAndGo(Placement.beginner()) }
                            .glassButton()
                    }
                    Button("Try the skills check again", systemImage: "arrow.counterclockwise") { begin(at: 0) }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .glassPanel(cornerRadius: 32, tint: player.tint.opacity(0.2))
            }
        }
    }

    private func saveAndGo(_ r: Placement.Result) {
        player.setPlacement(r, for: player.currentID)
        if !path.isEmpty { path.removeLast() }
        path.append(.path)
    }
}
