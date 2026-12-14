import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// A Fix-it mission: the bar that keeps going wrong, played until it goes
/// right three times in a row. A slip resets the run count, gently.
struct FixItView: View {
    let mission: Lesson
    @Binding var path: [Route]
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showHelpers") private var showHelpers = true

    @State private var session: WaitModeSession
    @State private var runs = 0
    @State private var heardWrong: Set<Int> = []
    @State private var line: String
    @State private var squashed = false
    @State private var demoing = false
    @State private var startedAt = Date()
    @State private var mistakes = 0
    private let layout: ScoreLayout

    init(mission: Lesson, path: Binding<[Route]>) {
        self.mission = mission
        _path = path
        _session = State(initialValue: WaitModeSession(lesson: mission))
        _line = State(initialValue: FixIt.streakLine(0))
        layout = ScoreLayout(lesson: mission)
    }

    private var pieceID: String? { FixIt.spot(fromMission: mission.id)?.lessonID }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                EarIndicator()
                Text("🐞 Fix-it mission").font(.display(30))
                Spacer()
                RunDots(runs: runs, tint: player.tint)
            }
            .padding(.top, 8)

            HStack(alignment: .top, spacing: 16) {
                Pip(mood: squashed ? .cheering : (heardWrong.isEmpty ? (demoing ? .dancing : .listening) : .oops), size: 110)
                SpeechBubble(text: line).font(.title3)
                Spacer()
            }

            ScoreView(layout: layout, states: eventStates, focusEvent: session.currentStep?.eventIndexes.first)
                .scorePaper()
                .frame(maxHeight: .infinity)

            if showHelpers {
                PianoKeyboardView(range: keyboardRange, expected: session.expected, correct: [], wrong: heardWrong, showNames: true)
                    .frame(height: 112)
                    .keyboardTray()
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .screenBackground(player.tint)
        .navigationTitle(mission.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Toggle("Helpers", isOn: $showHelpers).fixedSize()
                Button("Hear it", systemImage: "speaker.wave.2.fill") { hear() }
                    .disabled(demoing || squashed)
                    .voiceButton("Hear it", enabled: !demoing && !squashed) { hear() }
            }
        }
        .overlay {
            if squashed {
                SquashedOverlay(title: mission.title, xp: FixIt.xp) {
                    if let pieceID { path.removeLast(); path.append(.learn(pieceID)) }
                } done: { dismiss() }
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: squashed)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            ear.acquire()
            ear.expect(session.expected)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ear.expect([])
            ear.release()
        }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
        .countsAsPractice("learn")
    }

    // MARK: Flow

    private func hear() {
        demoing = true
        line = "Listen first. Then copy me, nice and slow."
        Task {
            await ear.demo(Teacher.demo(of: mission, tempoScale: 0.6), then: session.expected)
            demoing = false
            line = FixIt.streakLine(runs)
        }
    }

    private func handle(_ verdict: Verdict?) {
        guard let verdict, !squashed, !demoing else { return }
        switch session.handle(verdict) {
        case .advanced:
            heardWrong = []
            ear.expect(session.expected)
        case .finished:
            heardWrong = []
            if session.wrongAttempts == 0 { runs += 1 } else { runs = 0 }
            if runs >= FixIt.cleanRunsNeeded {
                ear.expect([])
                save()
                squashed = true
                line = FixIt.streakLine(runs)
                return
            }
            line = session.wrongAttempts == 0 ? FixIt.streakLine(runs)
                : "Made it to the end! Now once with no slips. Slow it right down."
            session.restart()
            ear.expect(session.expected)
        case .tryAgain(let heard):
            heardWrong = heard
            mistakes += 1
            if runs > 0 { line = "Oops, back to zero. That's okay: slow is smooth, smooth is fast." }
            else if mistakes % 3 == 0 { line = "Try it slower than you think. Tap Hear it if you'd like to listen again." }
            runs = 0
            ear.expect(session.expected)
        case .ignored:
            break
        }
    }

    private func save() {
        let result = LessonResult(lessonID: mission.id, playedAt: Date(), stars: 3, accuracy: 1, wrongAttempts: mistakes,
                                  seconds: Date().timeIntervalSince(startedAt), profileID: player.currentID,
                                  mode: "fixit", xp: FixIt.xp)
        modelContext.insert(result)
        try? modelContext.save()
    }

    // MARK: Drawing

    private var eventStates: [Int: EventState] {
        var out: [Int: EventState] = [:]
        for (i, step) in session.steps.enumerated() {
            let state: EventState
            if squashed || i < session.current { state = .done }
            else if i == session.current { state = heardWrong.isEmpty ? .current : .wrong }
            else { continue }
            for e in step.eventIndexes { out[e] = state }
        }
        return out
    }

    private var keyboardRange: ClosedRange<Int> {
        let notes = mission.events.flatMap(\.notes)
        var lo = (notes.min() ?? 60) - 4
        var hi = (notes.max() ?? 72) + 4
        if hi - lo < 24 { let pad = (24 - (hi - lo)) / 2; lo -= pad; hi += pad }
        while Piano.isBlack(lo) { lo -= 1 }
        while Piano.isBlack(hi) { hi += 1 }
        return lo...hi
    }
}

/// Three dots: perfect runs in a row.
private struct RunDots: View {
    let runs: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            ForEach(0..<FixIt.cleanRunsNeeded, id: \.self) { i in
                Image(systemName: i < runs ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(i < runs ? AnyShapeStyle(Color.green) : AnyShapeStyle(Color.primary.opacity(0.25)))
                    .scaleEffect(i < runs ? 1.1 : 1)
                    .animation(.spring(duration: 0.3, bounce: 0.5), value: runs)
            }
            Text("in a row").font(.headline).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .glassCapsule()
        .accessibilityLabel("\(runs) of \(FixIt.cleanRunsNeeded) perfect runs in a row")
    }
}

private struct SquashedOverlay: View {
    let title: String
    let xp: Int
    let inContext: () -> Void
    let done: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea()
            VStack(spacing: 20) {
                Text("🐞💥").font(.system(size: 80))
                Text("Bug squashed!").font(.display(48))
                Text(title).font(.title2).foregroundStyle(.secondary)
                Text("+\(xp) XP").font(.display(30)).foregroundStyle(.orange)
                Text("Now play the whole piece, so it fits back in.")
                    .font(.headline).foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Button("Play the whole piece", systemImage: "music.note", action: inContext)
                        .glassButton()
                        .voiceButton("Play the whole piece", action: inContext)
                    Button("Done", systemImage: "checkmark", action: done)
                        .glassButton(prominent: true, tint: .green)
                        .voiceButton("Done", action: done)
                }
                .controlSize(.extraLarge)
                .font(.title3.bold())
            }
            .padding(48)
            .glassPanel(cornerRadius: 44)
            ConfettiBurst(trigger: 1)
        }
    }
}

/// Bug Hunt: every trouble spot the app has noticed, and the ones squashed.
struct BugsView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query private var results: [LessonResult]

    var body: some View {
        let records = results.filter { player.owns($0.profileID) }.map(\.record)
        let board = FixIt.board(records, now: Date())
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 18) {
                Pip(mood: board.open.isEmpty ? .cheering : .talking, size: 140)
                SpeechBubble(text: board.open.isEmpty
                    ? "No bugs right now! When a bar keeps tripping you up, I'll spot it and we'll fix it together."
                    : FixIt.pitch(board.open[0]))
                    .font(.title3)
                VStack(spacing: 4) {
                    Text("\(board.squashed.count)").font(.display(56))
                    Text("BUGS SQUASHED").font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .glassPanel(cornerRadius: 28, tint: .green)
                Spacer(minLength: 0)
            }
            .frame(width: 380)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Bug Hunt").font(.display(34))
                    Text("Bars that keep going wrong, from all your playing. Squash one with three perfect runs in a row.")
                        .font(.headline).foregroundStyle(.secondary)
                    ForEach(Array(board.open.enumerated()), id: \.element.id) { i, bug in
                        HStack(spacing: 14) {
                            Image(systemName: "ladybug.fill").font(.title).foregroundStyle(.red).frame(width: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bug.title).font(.title3.bold())
                                Text("Slipped \(bug.slips) times on \(bug.days) day\(bug.days == 1 ? "" : "s")")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Squash it", systemImage: "scope") { path.append(.fixIt(bug.id)) }
                                .glassButton(prominent: i == 0, tint: i == 0 ? .green : nil)
                                .modifier(FirstVoice(enabled: i == 0) { path.append(.fixIt(bug.id)) })
                        }
                        .font(.headline)
                        .padding(18)
                        .glassPanel(cornerRadius: 24)
                    }
                    if !board.squashed.isEmpty {
                        Text("TROPHY CASE").font(.caption.weight(.heavy)).foregroundStyle(.secondary).padding(.top, 10)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                            ForEach(board.squashed) { bug in
                                HStack {
                                    Text("🐞").font(.title2).opacity(0.5)
                                    VStack(alignment: .leading) {
                                        Text(bug.title).font(.subheadline.bold()).lineLimit(1)
                                        if let d = bug.squashedAt {
                                            Text(d, format: .dateTime.month(.abbreviated).day()).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                                }
                                .padding(14)
                                .glassPanel(cornerRadius: 18)
                            }
                        }
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Bug Hunt")
    }
}

private struct FirstVoice: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if enabled { content.voiceButton("Squash it", action: action) } else { content }
    }
}
