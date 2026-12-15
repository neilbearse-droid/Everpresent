import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// Learn mode (wait mode): the score stops at each note or chord and waits
/// until it is played right. No timing pressure.
struct LearnView: View {
    let lesson: Lesson
    /// Called with the next lesson's id when the kid taps "Next lesson".
    var onNext: ((String) -> Void)?

    @Environment(EarSession.self) private var ear
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerState.self) private var player
    @AppStorage("showHelpers") private var showHelpers = true

    @State private var session: WaitModeSession
    @State private var heardWrong: Set<Int> = []
    @State private var finishTask: Task<Void, Never>?
    @State private var showFinish = false
    /// Where notes went wrong (for Fix-it missions).
    @State private var slips: [FixIt.Spot] = []
    /// What was heard instead at each step that needed another try (Pattern Coach).
    @State private var heardAt: [Int: Set<Int>] = [:]
    private let layout: ScoreLayout
    private let nextLessonID: String?

    init(lesson: Lesson, onNext: ((String) -> Void)? = nil) {
        self.lesson = lesson
        self.onNext = onNext
        _session = State(initialValue: WaitModeSession(lesson: lesson))
        layout = ScoreLayout(lesson: lesson)
        let all = LessonLibrary.all
        if let i = all.firstIndex(where: { $0.id == lesson.id }), i + 1 < all.count {
            nextLessonID = all[i + 1].id
        } else {
            nextLessonID = nil
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            header
            MicStatusBanner()

            ScoreView(layout: layout, states: eventStates, focusEvent: session.currentStep?.eventIndexes.first)
                .scorePaper()
                .frame(maxHeight: .infinity)

            FeedbackPill(text: message,
                         tint: session.isFinished ? .green : (heardWrong.isEmpty ? nil : .orange),
                         symbol: session.isFinished ? "checkmark.seal.fill" : (heardWrong.isEmpty ? "music.note" : "ear"))

            if showHelpers {
                PianoKeyboardView(range: keyboardRange,
                                  expected: session.expected,
                                  correct: [],
                                  wrong: heardWrong,
                                  showNames: true)
                    .frame(height: 124)
                    .keyboardTray()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: showHelpers)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .screenBackground(player.tint)
        .navigationTitle(lesson.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Toggle("Helpers", isOn: $showHelpers).fixedSize()
                Button("Start over", systemImage: "arrow.counterclockwise") { restart() }
            }
        }
        .overlay {
            if showFinish {
                FinishOverlay(stars: session.stars, accuracy: session.accuracy, hasNext: nextLessonID != nil,
                              playAgain: restart,
                              next: { if let nextLessonID { onNext?(nextLessonID) } },
                              done: { dismiss() })
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: showFinish)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            ear.acquire()
            ear.expect(session.expected)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ear.release()
        }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
        .countsAsPractice("learn")
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                EarIndicator()
                headerProgress
            }
            if let duetPartner { DuetLegend(partner: duetPartner) }
        }
        .padding(.top, 8)
    }

    /// Piano Partners: the partner, when this is a duet.
    private var duetPartner: DuetPartner? { lesson.id.hasPrefix(Duets.prefix) ? player.partner : nil }

    private var headerProgress: some View {
        GlassProgress(value: Double(session.isFinished ? session.steps.count : session.current) / Double(max(1, session.steps.count)),
                      tint: player.tint,
                      trailing: "\(min(session.current + (session.isFinished ? 0 : 1), session.steps.count)) / \(session.steps.count)")
    }

    private var eventStates: [Int: EventState] {
        var out: [Int: EventState] = [:]
        for (i, step) in session.steps.enumerated() {
            let state: EventState
            if session.isFinished || i < session.current { state = .done }
            else if i == session.current { state = heardWrong.isEmpty ? .current : .wrong }
            else { continue }
            for e in step.eventIndexes { out[e] = state }
        }
        // Rests before the current step count as done too.
        let currentBeat = session.currentStep?.beat ?? .infinity
        for (i, e) in lesson.events.enumerated() where e.isRest && e.beat < currentBeat { out[i] = .done }
        return out
    }

    private var message: String {
        if session.isFinished { return "You did it!" }
        guard let step = session.currentStep else { return "" }
        let names = step.notes.sorted().map(noteName).joined(separator: " + ")
        if !heardWrong.isEmpty {
            let heard = heardWrong.sorted().map(noteName).joined(separator: " and ")
            return showHelpers ? "I heard \(heard). Try \(names)." : "Not quite. Try again!"
        }
        if !showHelpers { return step.notes.count > 1 ? "Play the chord" : "Play the note" }
        let fingers = step.eventIndexes.compactMap { lesson.events[$0].fingers }.flatMap { $0 }
        if step.notes.count == 1, let f = fingers.first { return "Play \(names) with finger \(f)" }
        return "Play \(names)"
    }

    private var keyboardRange: ClosedRange<Int> {
        let notes = lesson.events.flatMap(\.notes)
        var lo = (notes.min() ?? 60) - 4
        var hi = (notes.max() ?? 72) + 4
        // At least two octaves, starting and ending on white keys.
        if hi - lo < 24 { let pad = (24 - (hi - lo)) / 2; lo -= pad; hi += pad }
        while Piano.isBlack(lo) { lo -= 1 }
        while Piano.isBlack(hi) { hi += 1 }
        return lo...hi
    }

    private func noteName(_ midi: Int) -> String {
        let flats = lesson.keySignature < 0
        return Piano.name(midi, preferFlats: flats)
            .replacingOccurrences(of: "#", with: "♯")
            .replacingOccurrences(of: "b", with: "♭")
    }

    // MARK: - Flow

    private func handle(_ verdict: Verdict?) {
        guard let verdict, !session.isFinished else { return }
        switch session.handle(verdict) {
        case .advanced:
            heardWrong = []
            ear.expect(session.expected)       // listen for the next step at once
        case .finished:
            heardWrong = []
            ear.expect([])
            save()
            finishTask?.cancel()
            finishTask = Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }   // "Start over" got there first
                showFinish = true
            }
        case .tryAgain(let heard):
            heardWrong = heard
            if let step = session.currentStep, let spot = FixIt.locate(lesson, beat: step.beat) { slips.append(spot) }
            heardAt[session.current, default: []].formUnion(heard)
            ear.expect(session.expected)       // fresh start for this step
        case .ignored:
            break
        }
    }

    private func restart() {
        finishTask?.cancel()
        showFinish = false
        heardWrong = []
        session.restart()
        slips = []
        heardAt = [:]
        ear.expect(session.expected)
    }

    private func save() {
        let end = session.finishedAt ?? Date()
        let result = LessonResult(lessonID: lesson.id, playedAt: end, stars: session.stars,
                                  accuracy: session.accuracy, wrongAttempts: session.wrongAttempts,
                                  seconds: end.timeIntervalSince(session.startedAt),
                                  profileID: player.currentID)
        result.slips = FixIt.encode(slips)
        if let partner = duetPartner { DuetResults.save(result, partner: partner, me: player.name, in: modelContext) }
        else { SkillStore.append(SkillCoach.attempts(lesson, slips: heardAt, date: end), for: player.currentID) }
        modelContext.insert(result)
        try? modelContext.save()
    }
}

private struct FinishOverlay: View {
    let stars: Int
    let accuracy: Double
    let hasNext: Bool
    let playAgain: () -> Void
    let next: () -> Void
    let done: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea()
            VStack(spacing: 22) {
                Text(stars == 3 ? "Perfect!" : (stars == 2 ? "Great playing!" : "Lesson complete!"))
                    .font(.display(48))
                StarsView(count: stars, size: 58, animated: true)
                Text("\(Int((accuracy * 100).rounded()))% right first time")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Button("Play again", systemImage: "arrow.counterclockwise", action: playAgain)
                        .glassButton()
                        .voiceButton("Play again", action: playAgain)
                    if hasNext {
                        Button("Next lesson", systemImage: "arrow.right", action: next)
                            .glassButton(prominent: true, tint: .green)
                            .voiceButton("Next lesson", action: next)
                    } else {
                        Button("Done", systemImage: "checkmark", action: done)
                            .glassButton(prominent: true, tint: .green)
                            .voiceButton("Done", action: done)
                    }
                }
                .controlSize(.extraLarge)
                .font(.title3.bold())
            }
            .padding(48)
            .glassPanel(cornerRadius: 44)
            ConfettiBurst(trigger: stars == 3 ? 1 : 0)
        }
    }
}
