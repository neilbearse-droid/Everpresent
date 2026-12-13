import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// The big chord name, with the next one waiting.
private struct ChordCard: View {
    let current: ChordSymbol?
    let next: ChordSymbol?
    var tint: Color = .blue

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 28) {
            Text(current?.name ?? "♪")
                .font(.display(120))
                .foregroundStyle(LinearGradient(colors: [.primary, tint], startPoint: .top, endPoint: .bottom))
                .contentTransition(.numericText())
                .animation(.snappy, value: current?.name)
            if let next {
                VStack(alignment: .leading, spacing: 0) {
                    Text("NEXT").font(.caption.weight(.black)).foregroundStyle(.secondary)
                    Text(next.name).font(.display(48)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Note names of a voicing, low to high: "C · E · G".
private func spelled(_ notes: [Int], flat: Bool) -> String {
    notes.map { ChordSymbol.noteName($0 % 12, flat: flat) }.joined(separator: " · ")
}

// MARK: - Practice (listening)

/// Play each chord of the chart on the real piano; the ear checks it.
struct ChartPracticeView: View {
    let spec: ChartSpec

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var results: [LessonResult]
    @Query private var logs: [PracticeLog]
    @AppStorage("showHelpers") private var showHelpers = true

    @State private var run = ChartRun(chords: [])
    @State private var heardWrong: Set<Int> = []
    @State private var flashCorrect: Set<Int> = []
    @State private var sparkSerial = 0
    @State private var startedAt = Date()
    @State private var finished = false
    @State private var rewards = GameRewards()
    @State private var confetti = 0

    private let range: ClosedRange<Int> = 53...81

    var body: some View {
        ZStack {
            VStack(spacing: 18) {
                HStack {
                    Text(spec.title).font(.display(34))
                    Spacer()
                    Toggle("Show keys", isOn: $showHelpers).fixedSize().font(.headline)
                    EarIndicator()
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .glassPanel(cornerRadius: 26)

                GlassProgress(value: run.progress)
                    .frame(height: 12)

                Spacer(minLength: 0)
                ChordCard(current: run.current, next: run.next, tint: .blue)
                Text(message)
                    .font(.title2.bold())
                    .foregroundStyle(heardWrong.isEmpty ? Color.secondary : Color.orange)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .glassCapsule(tint: heardWrong.isEmpty ? nil : .orange)
                Spacer(minLength: 0)

                ZStack {
                    PianoKeyboardView(range: range,
                                      expected: showHelpers ? Set(run.currentVoicing) : [],
                                      correct: flashCorrect,
                                      wrong: heardWrong,
                                      showNames: showHelpers)
                    KeySparks(range: range, notes: flashCorrect, trigger: sparkSerial)
                }
                .frame(height: 150)
                .keyboardTray()
            }
            .padding(24)
            .blur(radius: finished ? 6 : 0)

            if finished { finishCard }
        }
        .overlay { ConfettiBurst(trigger: confetti) }
        .screenBackground(player.tint)
        .navigationTitle("Practice")
        .onAppear {
            run = ChartRun(chords: ChordCharts.parse(spec.chords).chords, passes: 2)
            startedAt = Date()
            ear.acquire()
            ear.expect(Set(run.currentVoicing))
        }
        .onDisappear {
            ear.expect([])
            ear.release()
        }
        .countsAsPractice("songbook")
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
    }

    private var message: String {
        guard let chord = run.current else { return "Song complete!" }
        let flat = chord.flat
        if !heardWrong.isEmpty {
            return "Not quite. \(chord.name) is \(spelled(run.currentVoicing, flat: flat))."
        }
        return showHelpers ? "Play \(chord.name): \(spelled(run.currentVoicing, flat: flat))" : "Play \(chord.name)"
    }

    private var finishCard: some View {
        VStack(spacing: 18) {
            Text("Song complete!").font(.display(44))
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    Image(systemName: i < run.stars ? "star.fill" : "star")
                        .font(.system(size: 44)).foregroundStyle(.yellow)
                }
            }
            Text("\(run.cleanChords) of \(run.total) chords right first time")
                .font(.headline).foregroundStyle(.secondary)
            Label("+\(run.xp) XP", systemImage: "bolt.fill").font(.title2.bold()).foregroundStyle(.yellow)
            GameRewardsStrip(rewards: rewards).frame(maxWidth: 520)
            Text("Next: put the real song on and press Jam to play along.")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Button { dismiss() } label: { Label("Done", systemImage: "checkmark").frame(minWidth: 140) }
                    .glassButton()
                Button { restart() } label: { Label("Again", systemImage: "arrow.clockwise").frame(minWidth: 140) }
                    .glassButton(prominent: true, tint: .blue)
            }
            .font(.title3.bold())
        }
        .padding(36)
        .glassPanel(cornerRadius: 40)
    }

    private func handle(_ verdict: Verdict?) {
        guard !finished, let verdict, verdict.expected == Set(run.currentVoicing) else { return }
        if verdict.isCorrect {
            flashCorrect = verdict.expected
            sparkSerial += 1
            heardWrong = []
            run.played()
            if run.isFinished {
                ear.expect([])
                finish()
            } else {
                ear.expect(Set(run.currentVoicing))
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    flashCorrect = []
                }
            }
        } else if !verdict.wrong.isEmpty {
            heardWrong = verdict.wrong
            run.missed()
        }
    }

    private func restart() {
        finished = false
        run = ChartRun(chords: run.chords, passes: 2)
        heardWrong = []
        startedAt = Date()
        ear.expect(Set(run.currentVoicing))
    }

    private func finish() {
        let lessonID = "songbook:\(spec.id)"
        let seconds = Date().timeIntervalSince(startedAt)
        let mine = results.filter { player.owns($0.profileID) }
        let before = mine.map(\.record)
        let now = PlayRecord(lessonID: lessonID, date: Date(), stars: run.stars, accuracy: run.accuracy,
                             xp: run.xp, mode: "songbook", seconds: seconds)
        let after = before + [now]
        let streak = Game.streak(logs, owner: player.owns)
        var r = GameRewards()
        r.levelBefore = PlayerLevel(xp: Game.totalXP(before))
        r.levelAfter = PlayerLevel(xp: Game.totalXP(after))
        r.badges = Achievements.newlyEarned(before: AchievementFacts(records: before, streak: streak),
                                            after: AchievementFacts(records: after, streak: max(streak, 1)))
        let (todayBefore, older) = Game.split(before)
        r.questsReady = DailyQuests.quests(on: Date()).filter {
            !$0.isDone(today: todayBefore, everBefore: older) && $0.isDone(today: todayBefore + [now], everBefore: older)
        }
        rewards = r
        modelContext.insert(LessonResult(lessonID: lessonID, playedAt: Date(), stars: run.stars, accuracy: run.accuracy,
                                         wrongAttempts: run.mistakes, seconds: seconds, profileID: player.currentID,
                                         mode: "songbook", xp: run.xp))
        try? modelContext.save()
        finished = true
        confetti += 1
    }
}

// MARK: - Jam (no listening)

/// Play along with the real recording. The microphone stays off, so the
/// speaker can't confuse it; chords move on a visual beat.
struct JamView: View {
    let spec: ChartSpec

    @Environment(PlayerState.self) private var player
    @State private var chords: [ChordSymbol] = []
    @State private var voicings: [[Int]] = []
    @State private var tempo = 90
    @State private var beatsPerChord = 4
    @State private var transpose = 0
    @State private var playing = false
    @State private var startedAt = Date()

    private let range: ClosedRange<Int> = 41...81

    var body: some View {
        VStack(spacing: 18) {
            controls
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing)) { context in
                let state = position(at: context.date)
                VStack(spacing: 18) {
                    beatDots(state)
                    Spacer(minLength: 0)
                    if state.countIn > 0 {
                        Text("\(state.countIn)")
                            .font(.display(140))
                            .foregroundStyle(.orange)
                            .contentTransition(.numericText(countsDown: true))
                    } else {
                        ChordCard(current: chord(state.index), next: chord(state.index + 1), tint: .orange)
                    }
                    chartStrip(state.index)
                    Spacer(minLength: 0)
                    PianoKeyboardView(range: range,
                                      expected: Set(voicing(state.index)),
                                      correct: bassKey(state.index),
                                      wrong: [],
                                      showNames: true)
                        .frame(height: 150)
                        .keyboardTray()
                }
            }
        }
        .padding(24)
        .screenBackground(.orange)
        .navigationTitle("Jam: \(spec.title)")
        .countsAsPractice("jam")
        .onAppear {
            tempo = spec.tempo
            rebuild()
        }
        .onChange(of: transpose) { rebuild() }
        .onChange(of: tempo) { if playing { startedAt = Date() } }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button {
                playing.toggle()
                if playing { startedAt = Date() }
            } label: {
                Label(playing ? "Stop" : "Start", systemImage: playing ? "stop.fill" : "play.fill")
                    .font(.title2.bold()).frame(minWidth: 130)
            }
            .glassButton(prominent: true, tint: playing ? .red : .orange)
            Stepper("\(tempo) bpm", value: $tempo, in: 40...200, step: 2).fixedSize().font(.headline)
            Picker("Beats per chord", selection: $beatsPerChord) {
                Text("2 beats").tag(2)
                Text("4 beats").tag(4)
                Text("8 beats").tag(8)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 280)
            Stepper("Key \(transpose >= 0 ? "+" : "")\(transpose)", value: $transpose, in: -6...6).fixedSize().font(.headline)
            Spacer()
            Label("Mic off: play the real song on a speaker", systemImage: "mic.slash.fill")
                .font(.subheadline.bold()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .glassPanel(cornerRadius: 26)
    }

    private struct Position {
        var index: Int
        var beat: Int
        var countIn: Int
    }

    /// Where we are: a four-beat count-in, then chord after chord, looping.
    private func position(at date: Date) -> Position {
        guard playing, !chords.isEmpty else { return Position(index: 0, beat: 0, countIn: 0) }
        let secondsPerBeat = 60.0 / Double(tempo)
        let beats = Int(date.timeIntervalSince(startedAt) / secondsPerBeat)
        if beats < 4 { return Position(index: 0, beat: beats, countIn: 4 - beats) }
        let b = beats - 4
        return Position(index: (b / beatsPerChord) % chords.count, beat: b % beatsPerChord, countIn: 0)
    }

    private func beatDots(_ state: Position) -> some View {
        HStack(spacing: 14) {
            ForEach(0..<beatsPerChord, id: \.self) { i in
                Circle()
                    .fill(playing && state.countIn == 0 && i == state.beat ? Color.orange : Color.white.opacity(0.2))
                    .frame(width: i == 0 ? 26 : 20, height: i == 0 ? 26 : 20)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
        .glassCapsule()
    }

    private func chartStrip(_ current: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(chords.enumerated()), id: \.offset) { i, c in
                    Text(c.name)
                        .font(.title3.bold())
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassCapsule(tint: i == current && playing ? .orange : nil)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func chord(_ i: Int) -> ChordSymbol? {
        chords.isEmpty ? nil : chords[((i % chords.count) + chords.count) % chords.count]
    }

    private func voicing(_ i: Int) -> [Int] {
        voicings.isEmpty ? [] : voicings[((i % voicings.count) + voicings.count) % voicings.count]
    }

    /// The left-hand bass note, shown in green.
    private func bassKey(_ i: Int) -> Set<Int> {
        guard let c = chord(i) else { return [] }
        return [ChordCharts.bass(c) - 12 >= range.lowerBound ? ChordCharts.bass(c) - 12 : ChordCharts.bass(c)]
    }

    private func rebuild() {
        let base = ChordCharts.parse(spec.chords).chords
        chords = base.map { $0.transposed(transpose) }
        voicings = ChordCharts.voicings(chords)
    }
}
