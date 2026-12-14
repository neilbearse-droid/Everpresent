import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// Pip Says: Pip plays a tune, the kid plays it back. Every round adds a
/// note. One wrong note gets a second chance; the second one ends the game.
struct PipSaysView: View {
    enum Phase { case ready, listening, playing, celebrating, finished }

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var results: [LessonResult]
    @Query private var logs: [PracticeLog]
    @AppStorage("victoryChimes") private var chimes = true

    @State private var phase: Phase = .ready
    @State private var game = PipSays(keys: [60, 62, 64, 65, 67], seed: 1)
    @State private var lit: Int?
    @State private var correctKey: Int?
    @State private var wrongKey: Int?
    @State private var mood: Pip.Mood = .idle
    @State private var line = "Ready? Watch my keys, then play them back."
    @State private var startedAt = Date()
    @State private var outcome: ArcadeOutcome?
    @State private var flow: Task<Void, Never>?
    @State private var sparkSerial = 0

    private var range: ClosedRange<Int> {
        let low = (game.keys.min() ?? 60) - 2
        let high = (game.keys.max() ?? 72) + 2
        return low...high
    }

    var body: some View {
        ZStack {
            VStack(spacing: 18) {
                HStack(alignment: .center, spacing: 24) {
                    Pip(mood: mood, size: 170)
                    VStack(alignment: .leading, spacing: 12) {
                        SpeechBubble(text: line)
                        HStack(spacing: 14) {
                            Label("Round \(game.round)", systemImage: "flag.fill")
                                .padding(.horizontal, 16).padding(.vertical, 8).glassCapsule()
                            Label(game.secondChanceUsed ? "No second chance left" : "1 second chance",
                                  systemImage: game.secondChanceUsed ? "heart.slash" : "heart.fill")
                                .foregroundStyle(game.secondChanceUsed ? Color.secondary : Color.pink)
                                .padding(.horizontal, 16).padding(.vertical, 8).glassCapsule()
                            EarIndicator()
                        }
                        .font(.headline)
                    }
                    Spacer(minLength: 0)
                }
                progressDots
                    .frame(maxHeight: .infinity)
                ZStack {
                    PianoKeyboardView(range: range,
                                      expected: Self.set(lit),
                                      correct: Self.set(correctKey),
                                      wrong: Self.set(wrongKey),
                                      showNames: true)
                    KeySparks(range: range, notes: Self.set(correctKey), trigger: sparkSerial)
                }
                .frame(height: 200)
                .keyboardTray()
            }
            .padding(28)
            .blur(radius: phase == .ready || phase == .finished ? 6 : 0)

            if phase == .ready { readyCard }
            if phase == .finished, let outcome {
                ArcadeFinishView(outcome: outcome, again: { reset() }, done: { dismiss() })
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .screenBackground(.teal)
        .navigationTitle("\(player.buddy.name) Says")
        .animation(.snappy, value: phase)
        .onAppear {
            ear.acquire()
            reset()
        }
        .onDisappear {
            flow?.cancel()
            ear.cancelDemo()
            ear.expect([])
            ear.release()
        }
        .countsAsPractice("arcade-pip-says")
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
    }

    // MARK: Pieces

    /// One dot per note in the tune: filled as the kid plays them back.
    private var progressDots: some View {
        let count = game.sequence.count
        let done = phase == .playing || phase == .celebrating ? game.position : 0
        let full = phase == .celebrating
        return HStack(spacing: 14) {
            ForEach(0..<count, id: \.self) { i in
                let filled = full || i < done
                Circle()
                    .fill(filled ? AnyShapeStyle(Color.mint.gradient) : AnyShapeStyle(Color.white.opacity(0.18)))
                    .frame(width: 34, height: 34)
                    .overlay(Circle().stroke(i == done && phase == .playing ? Color.white : Color.clear, lineWidth: 3))
                    .scaleEffect(filled ? 1.1 : 1)
                    .animation(.spring(duration: 0.3), value: filled)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .glassCapsule()
    }

    private var readyCard: some View {
        let board = ArcadeBoard(results: results, profiles: profiles)
        let best = board.best(.pipSays, for: player.currentID)
        return VStack(spacing: 18) {
            Pip(mood: .cheering, size: 120)
            Text("\(player.buddy.name) Says").font(.display(54))
            Text("I play a little tune. You play it back.\nEvery round, I add one more note.")
                .font(.title3.weight(.semibold)).multilineTextAlignment(.center).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                chip("Your best", best > 0 ? "\(best) notes" : "–")
                if let rival = board.rival(.pipSays, me: player.currentID) {
                    chip("\(rival.name)'s best", "\(rival.score) notes")
                }
                chip("Gold", "\(ArcadeGame.pipSays.medalScores[2]) notes")
            }
            Button {
                begin()
            } label: {
                Label("Start", systemImage: "play.fill").font(.title.bold()).frame(minWidth: 220)
            }
            .glassButton(prominent: true, tint: .teal)
            .voiceButton("Start") { begin() }
        }
        .padding(40)
        .glassPanel(cornerRadius: 40)
    }

    private func chip(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary)
            Text(value).font(.title2.bold().monospacedDigit())
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .glassPanel(cornerRadius: 18)
    }

    // MARK: Flow

    private func reset() {
        flow?.cancel()
        let finished = Set(results.filter { player.owns($0.profileID) && $0.stars > 0 }.map(\.lessonID))
        game = PipSays(keys: ArcadeNotes.pipSaysKeys(finishedLessons: finished), seed: UInt64.random(in: 1...UInt64.max))
        lit = nil; correctKey = nil; wrongKey = nil
        mood = .idle
        line = "Ready? Watch my keys, then play them back."
        outcome = nil
        ear.expect([])
        phase = .ready
    }

    private func begin() {
        startedAt = Date()
        demonstrate(intro: "Watch and listen…")
    }

    /// Pip plays the whole tune, lighting each key, then listens.
    private func demonstrate(intro: String) {
        flow?.cancel()
        flow = Task {
            phase = .listening
            mood = .talking
            line = intro
            correctKey = nil; wrongKey = nil
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            // Longer tunes go a little quicker, like a real game.
            let gap = game.sequence.count > 6 ? 0.42 : 0.55
            let notes = game.sequence.enumerated().map { i, m in
                DemoNote(midi: m, start: Double(i) * gap, duration: gap * 0.9, step: i)
            }
            mood = .dancing
            let tune = game.sequence
            let lights = Task {
                for (i, m) in tune.enumerated() {
                    if i > 0 { try? await Task.sleep(for: .seconds(gap)) }
                    guard !Task.isCancelled else { return }
                    lit = m
                }
                try? await Task.sleep(for: .seconds(gap * 0.9))
                lit = nil
            }
            await ear.demo(notes, then: Self.set(game.expected))
            lights.cancel()
            lit = nil
            guard !Task.isCancelled else { return }
            mood = .listening
            line = "Your turn! \(game.sequence.count) notes."
            phase = .playing
        }
    }

    private func handle(_ verdict: Verdict?) {
        guard phase == .playing, let verdict, let expected = game.expected, verdict.expected == [expected] else { return }
        let played: Int
        if verdict.isCorrect {
            played = expected
        } else if let wrong = verdict.wrong.sorted().first {
            played = wrong
        } else {
            return
        }
        switch game.play(played) {
        case .correct:
            flashCorrect(played)
            ear.expect(Self.set(game.expected))
        case .roundComplete:
            flashCorrect(played)
            ear.expect([])
            phase = .celebrating
            mood = .cheering
            line = cheer()
            flow?.cancel()
            flow = Task {
                if chimes {
                    let up = [72, 76, 79]
                    let chime = up.enumerated().map { DemoNote(midi: $0.element, start: Double($0.offset) * 0.08, duration: 0.2, step: 0) }
                    await ear.demo(chime, then: [])
                }
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                demonstrate(intro: "Round \(game.round): one more note!")
            }
        case .secondChance:
            wrongKey = played
            mood = .oops
            ear.expect([])
            demonstrate(intro: "Oops! Second chance: listen again.")
        case .gameOver:
            wrongKey = played
            mood = .oops
            ear.expect([])
            finish()
        }
    }

    private static func set(_ note: Int?) -> Set<Int> {
        guard let note else { return [] }
        return [note]
    }

    private func flashCorrect(_ note: Int) {
        correctKey = note
        wrongKey = nil
        sparkSerial += 1
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            if correctKey == note { correctKey = nil }
        }
    }

    private func cheer() -> String {
        let n = game.score
        let lines = ["Yes! \(n) notes!", "Nailed it! \(n) in a row.", "Great memory! \(n) notes.",
                     "You're on fire! \(n) notes."]
        return lines[n % lines.count]
    }

    private func finish() {
        flow?.cancel()
        let score = game.score
        let detail = score >= 3 ? "You remembered a \(score)-note tune!" : "Every round makes your ears sharper."
        outcome = ArcadeSaver.finish(.pipSays, score: score, accuracy: 1, seconds: Date().timeIntervalSince(startedAt),
                                     bestStreak: score, detail: detail, results: results, profiles: profiles,
                                     logs: logs, player: player, context: modelContext)
        line = "Great game!"
        phase = .finished
    }
}
