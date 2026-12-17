import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// Note Rush: 60 seconds to play as many notes as you can read. A streak
/// raises the multiplier; a wrong note only resets the streak.
struct NoteRushView: View {
    enum Phase { case ready, countdown, playing, finished }

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var results: [LessonResult]
    @Query private var logs: [PracticeLog]
    @AppStorage("showHelpers") private var showHelpers = true

    @State private var phase: Phase = .ready
    @State private var rush = NoteRush(pool: [60, 62, 64, 65, 67], seed: 1)
    @State private var pool = ArcadeNotes.pool(finishedLessons: [])
    @State private var preferFlat = false
    @State private var endsAt = Date()
    @State private var remaining = NoteRush.seconds
    @State private var flash: NoteMark = .normal
    @State private var wrongKeys: Set<Int> = []
    @State private var lastPoints = 0
    @State private var pointsSerial = 0
    @State private var sparkSerial = 0
    @State private var sparkNotes: Set<Int> = []
    @State private var shake: CGFloat = 0
    @State private var outcome: ArcadeOutcome?
    @State private var clock: Task<Void, Never>?

    private var range: ClosedRange<Int> { pool.usesBass ? 43...79 : 55...79 }

    var body: some View {
        ZStack {
            VStack(spacing: 14) {
                topBar
                ZStack(alignment: .top) {
                    GrandStaffView(chords: [[StaffNote(midi: rush.target, mark: flash, preferFlat: preferFlat)]],
                                   maxSpace: 30)
                        .scorePaper()
                        .modifier(ShakeEffect(amount: shake))
                    if pointsSerial > 0 {
                        Text("+\(lastPoints)")
                            .font(.display(48))
                            .foregroundStyle(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom))
                            .shadow(color: .orange.opacity(0.5), radius: 8)
                            .id(pointsSerial)
                            .transition(.asymmetric(insertion: .scale(scale: 0.4).combined(with: .opacity),
                                                    removal: .move(edge: .top).combined(with: .opacity)))
                            .padding(.top, 20)
                    }
                }
                .frame(maxHeight: .infinity)
                ZStack {
                    PianoKeyboardView(range: range,
                                      expected: showHelpers && phase == .playing ? [rush.target] : [],
                                      correct: sparkNotes,
                                      wrong: wrongKeys,
                                      showNames: showHelpers)
                    KeySparks(range: range, notes: sparkNotes, trigger: sparkSerial)
                }
                .frame(height: 120)
                .keyboardTray()
            }
            .padding(24)
            .blur(radius: phase == .playing ? 0 : 6)
            .allowsHitTesting(phase == .playing)

            switch phase {
            case .ready: readyCard
            case .countdown: ArcadeCountdown { start() }
            case .playing: EmptyView()
            case .finished:
                if let outcome {
                    ArcadeFinishView(outcome: outcome, again: { reset() }, done: { dismiss() })
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
        }
        .screenBackground(.orange)
        .navigationTitle("Note Rush")
        .animation(.snappy, value: phase)
        .onAppear {
            ear.acquire()
            reset()
        }
        .onDisappear {
            clock?.cancel()
            // Stop the next-note task from re-arming the ear after we leave.
            if phase == .playing || phase == .countdown { phase = .ready }
            ear.release()
        }
        .countsAsPractice("arcade-rush")
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
    }

    // MARK: Pieces

    private var topBar: some View {
        let fraction = max(0, remaining / NoteRush.seconds)
        return HStack(spacing: 16) {
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: 8)
                Circle().trim(from: 0, to: fraction)
                    .stroke(remaining < 10 ? Color.red : Color.yellow, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(remaining.rounded(.up)))")
                    .font(.system(size: 26, weight: .black, design: .rounded))
                    .contentTransition(.numericText(countsDown: true))
            }
            .frame(width: 70, height: 70)
            VStack(alignment: .leading, spacing: 0) {
                Text("SCORE").font(.caption.weight(.black)).foregroundStyle(.secondary)
                Text("\(rush.score)")
                    .font(.display(48))
                    .contentTransition(.numericText())
                    .animation(.snappy, value: rush.score)
            }
            Spacer()
            multiplierBadge
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if let target = beatTarget {
                    Label(target, systemImage: "flag.checkered").font(.headline)
                }
                Text(pool.name).font(.caption.bold()).foregroundStyle(.secondary)
            }
            EarIndicator()
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .glassPanel(cornerRadius: 28)
    }

    private var multiplierBadge: some View {
        let m = rush.multiplier
        let colors: [Color] = [.white, .yellow, .orange, .pink]
        return HStack(spacing: 10) {
            Image(systemName: "flame.fill")
                .foregroundStyle(m > 1 ? colors[m - 1] : Color.secondary)
                .symbolEffect(.bounce, value: m)
            Text("×\(m)").font(.display(40)).contentTransition(.numericText())
            if let left = rush.toNextMultiplier {
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { i in
                        Circle()
                            .fill(i < 5 - left ? colors[min(3, m)] : Color.white.opacity(0.2))
                            .frame(width: 10, height: 10)
                    }
                }
            } else {
                Text("MAX").font(.caption.weight(.black)).foregroundStyle(.pink)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .glassCapsule(tint: m > 1 ? colors[m - 1] : nil)
        .animation(.spring(duration: 0.4), value: m)
    }

    private var readyCard: some View {
        let board = ArcadeBoard(results: results, profiles: profiles)
        let best = board.best(.noteRush, for: player.currentID)
        return VStack(spacing: 18) {
            Image(systemName: "bolt.fill").font(.system(size: 60)).foregroundStyle(.yellow)
            Text("Note Rush").font(.display(54))
            Text("A note appears. Play it on the piano.\nChain 5 in a row to multiply your points.")
                .font(.title3.weight(.semibold)).multilineTextAlignment(.center).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                chip("Your best", best > 0 ? "\(best)" : "–")
                if let rival = board.rival(.noteRush, me: player.currentID) {
                    chip("\(rival.name)'s best", "\(rival.score)")
                }
                chip("Gold", "\(ArcadeGame.noteRush.medalScores[2])")
            }
            Toggle("Show the key to press", isOn: $showHelpers).fixedSize().font(.headline)
            Button {
                phase = .countdown
            } label: {
                Label("Start", systemImage: "play.fill").font(.title.bold()).frame(minWidth: 220)
            }
            .glassButton(prominent: true, tint: .orange)
            .voiceButton("Start") { phase = .countdown }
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

    private var beatTarget: String? {
        let board = ArcadeBoard(results: results, profiles: profiles)
        let mine = board.best(.noteRush, for: player.currentID)
        if let rival = board.rival(.noteRush, me: player.currentID), rival.score >= rush.score {
            return "Beat \(rival.name): \(rival.score)"
        }
        if mine > 0 && mine >= rush.score { return "Your best: \(mine)" }
        if mine > 0 { return "New record!" }
        return nil
    }

    // MARK: Flow

    private func reset() {
        clock?.cancel()
        let finished = Set(results.filter { player.owns($0.profileID) && $0.stars > 0 }.map(\.lessonID))
        pool = ArcadeNotes.pool(finishedLessons: finished)
        rush = NoteRush(pool: pool.notes, seed: UInt64.random(in: 1...UInt64.max))
        remaining = NoteRush.seconds
        flash = .normal
        wrongKeys = []
        sparkNotes = []
        pointsSerial = 0
        outcome = nil
        ear.expect([])
        phase = .ready
    }

    private func start() {
        phase = .playing
        endsAt = Date().addingTimeInterval(NoteRush.seconds)
        showTarget()
        clock = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                let left = endsAt.timeIntervalSinceNow
                remaining = max(0, left)
                if left <= 0 { break }
            }
            if !Task.isCancelled { finish() }
        }
    }

    private func showTarget() {
        preferFlat = Piano.isBlack(rush.target) && Bool.random()
        flash = .normal
        ear.expect([rush.target])
    }

    private func handle(_ verdict: Verdict?) {
        guard phase == .playing, let verdict, verdict.expected == [rush.target] else { return }
        if verdict.isCorrect {
            let played = rush.target
            let points = rush.hit()
            lastPoints = points
            withAnimation(.spring(duration: 0.3)) { pointsSerial += 1 }
            sparkNotes = [played]
            sparkSerial += 1
            wrongKeys = []
            flash = .correct
            // Straight on to the next note: speed is the game.
            Task {
                try? await Task.sleep(for: .milliseconds(160))
                guard phase == .playing else { return }
                sparkNotes = []
                showTarget()
            }
        } else if !verdict.wrong.isEmpty {
            rush.miss()
            wrongKeys = verdict.wrong
            flash = .wrong
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                if phase == .playing && flash == .wrong { flash = .normal; wrongKeys = [] }
            }
        }
    }

    private func finish() {
        guard phase == .playing else { return }
        ear.expect([])
        let detail = "\(rush.hits) notes · best streak \(rush.bestStreak) · \(Int((rush.accuracy * 100).rounded()))% right"
        outcome = ArcadeSaver.finish(.noteRush, score: rush.score, accuracy: rush.accuracy, seconds: NoteRush.seconds,
                                     bestStreak: rush.bestStreak, detail: detail, results: results,
                                     profiles: profiles, logs: logs, player: player, context: modelContext)
        phase = .finished
    }
}

/// A side-to-side shake for a wrong note.
struct ShakeEffect: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 4), y: 0))
    }
}
