import PianoEar
import PianoLessons
import QuartzCore
import SwiftData
import SwiftUI

/// Melody Maker: play along to a visual beat and the app writes your tune
/// out as real sheet music. Save it to My Pieces, and your sibling can learn
/// it like any other song.
struct MelodyMakerView: View {
    @Binding var path: [Route]
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext

    private enum Phase { case setup, countIn, recording, done }

    @State private var phase: Phase = .setup
    @State private var tempo = 80.0
    @State private var beatsPerBar = 4
    @State private var bars = 4
    @State private var downbeat: Double = 0
    @State private var heard: [(midi: Int, seconds: Double)] = []
    @State private var lesson: Lesson?
    @State private var title = ""
    @State private var saved = false
    @State private var demoing = false

    private var defaultTitle: String { player.name.map { "\($0)'s Song" } ?? "My Song" }
    private var secondsPerBeat: Double { 60 / tempo }
    private var totalBeats: Double { Double(beatsPerBar * bars) }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 16) {
                EarIndicator()
                Text("✍️ Melody Maker").font(.display(40))
                Spacer()
            }
            HStack(alignment: .top, spacing: 14) {
                Pip(mood: phase == .recording ? .dancing : (phase == .done ? .cheering : .talking), size: 100)
                SpeechBubble(text: speech).font(.title3)
                Spacer()
            }
            switch phase {
            case .setup: setup
            case .countIn, .recording: beatView
            case .done: result
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Melody Maker")
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; ear.acquire(); ear.expect([]) }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; ear.release() }
        .onChange(of: ear.recentNotes.last?.onsetTime) { collect() }
        .countsAsPractice("compose")
    }

    private var speech: String {
        switch phase {
        case .setup: "Make up your own tune! Pick a speed, then play along with the beat. I'll write it down as real music."
        case .countIn: "Get ready… play when the dots go green!"
        case .recording: "Keep going! Long notes, short notes, anything you like."
        case .done: lesson.map(Composer.reaction) ?? ""
        }
    }

    // MARK: Setup

    private var setup: some View {
        VStack(spacing: 22) {
            HStack(spacing: 30) {
                Picker("Speed", selection: $tempo) {
                    Text("Slow").tag(66.0); Text("Medium").tag(80.0); Text("Fast").tag(100.0)
                }
                .pickerStyle(.segmented).frame(width: 320)
                Picker("Beats", selection: $beatsPerBar) {
                    Text("4 beats (march)").tag(4); Text("3 beats (waltz)").tag(3)
                }
                .pickerStyle(.segmented).frame(width: 340)
                Picker("Length", selection: $bars) {
                    Text("4 bars").tag(4); Text("8 bars").tag(8)
                }
                .pickerStyle(.segmented).frame(width: 220)
            }
            Button("Start", systemImage: "record.circle") { start() }
                .glassButton(prominent: true, tint: player.tint)
                .font(.display(30))
                .disabled(ear.status != .running)
                .voiceButton("Start") { start() }
            Text("Tip: start with 4 or 5 notes you like, and end on C. It sounds finished there.")
                .font(.headline).foregroundStyle(.secondary)
        }
        .padding(24)
        .glassPanel()
    }

    // MARK: Recording

    private var beatView: some View {
        TimelineView(.animation) { context in
            let now = CACurrentMediaTime()
            let beat = (now - downbeat) / secondsPerBeat
            VStack(spacing: 20) {
                if beat < 0 {
                    Text("\(Int(ceil(-beat)))").font(.display(120)).contentTransition(.numericText())
                } else {
                    Text("Bar \(min(bars, Int(beat) / beatsPerBar + 1)) of \(bars)").font(.display(40))
                }
                HStack(spacing: 18) {
                    ForEach(0..<beatsPerBar, id: \.self) { i in
                        let on = beat >= -Double(beatsPerBar) && Int(floor(beat)).mod(beatsPerBar) == i && beat - floor(beat) < 0.35
                        Circle()
                            .fill(beat < 0 ? Color.orange : Color.green)
                            .opacity(on ? 1 : 0.2)
                            .frame(width: i == 0 ? 70 : 54, height: i == 0 ? 70 : 54)
                            .scaleEffect(on ? 1.2 : 1)
                    }
                }
                if beat >= 0 {
                    ProgressView(value: min(beat, totalBeats), total: totalBeats).tint(.green).frame(width: 500)
                    Text(heard.suffix(8).map { Piano.name($0.midi).replacingOccurrences(of: "#", with: "♯") }.joined(separator: "  "))
                        .font(.display(30)).foregroundStyle(.secondary)
                    Button("Finish early", systemImage: "stop.fill") { finish() }.glassButton()
                }
            }
            .onChange(of: beat >= totalBeats) { _, over in if over { finish() } }
            .onChange(of: beat >= 0) { _, on in if on, phase == .countIn { phase = .recording } }
        }
    }

    private func start() {
        heard = []
        saved = false
        title = defaultTitle
        // One bar of count-in.
        downbeat = CACurrentMediaTime() + Double(beatsPerBar) * secondsPerBeat
        phase = .countIn
    }

    private func collect() {
        guard phase == .countIn || phase == .recording else { return }
        let earliest = downbeat - secondsPerBeat * 0.3
        let known = Set(heard.map { "\($0.midi)@\($0.seconds)" })
        for n in ear.recentNotes where n.onsetTime >= earliest {
            let s = n.onsetTime - downbeat
            guard s < totalBeats * secondsPerBeat, !known.contains("\(n.midi)@\(s)") else { continue }
            heard.append((n.midi, s))
        }
    }

    private func finish() {
        guard phase == .recording || phase == .countIn else { return }
        collect()
        lesson = Composer.compose(Composer.played(heard.map { ($0.midi, max(0, $0.seconds)) }, tempo: tempo),
                                  title: title, tempo: tempo, beatsPerBar: beatsPerBar, bars: bars)
        phase = .done
    }

    // MARK: Result

    private var result: some View {
        VStack(spacing: 16) {
            if let lesson {
                ScoreView(layout: ScoreLayout(lesson: lesson), states: [:], focusEvent: nil)
                    .scorePaper()
                    .frame(minHeight: 260)
                HStack(spacing: 14) {
                    TextField("Name your song", text: $title)
                        .font(.title2.bold())
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 360)
                        .disabled(saved)
                    Button("Hear it", systemImage: "speaker.wave.2.fill") { hear(lesson) }
                        .glassButton(tint: player.tint)
                        .disabled(demoing)
                        .voiceButton("Hear it", enabled: !demoing) { hear(lesson) }
                    if saved {
                        Button("Learn it", systemImage: "music.note") { path.append(.learn(lesson.id)) }
                            .glassButton(prominent: true, tint: .green)
                            .voiceButton("Learn it") { path.append(.learn(lesson.id)) }
                    } else {
                        Button("Save to My Pieces", systemImage: "square.and.arrow.down.fill") { save(lesson) }
                            .glassButton(prominent: true, tint: .green)
                            .disabled(lesson.events.allSatisfy { $0.isRest })
                            .voiceButton("Save", enabled: !lesson.events.allSatisfy { $0.isRest }) { save(lesson) }
                    }
                    Button("Try again", systemImage: "arrow.counterclockwise") { phase = .setup }
                        .glassButton()
                        .voiceButton("Try again") { phase = .setup }
                }
                if saved {
                    Text("Saved! It's in My Pieces now, so anyone in the family can learn it.")
                        .font(.headline).foregroundStyle(.green)
                }
            }
        }
    }

    private func hear(_ lesson: Lesson) {
        demoing = true
        Task {
            await ear.demo(Teacher.demo(of: lesson, tempoScale: 1), then: [])
            demoing = false
        }
    }

    private func save(_ lesson: Lesson) {
        var named = lesson
        named.title = title.trimmingCharacters(in: .whitespaces).isEmpty ? defaultTitle : title
        do { try PieceStore.save(named) } catch { return }
        self.lesson = named
        modelContext.insert(LessonResult(lessonID: named.id, playedAt: Date(), stars: 1, accuracy: 1, wrongAttempts: 0,
                                         seconds: 0, profileID: player.currentID, mode: "compose", xp: 15))
        try? modelContext.save()
        saved = true
    }
}

private extension Int {
    func mod(_ n: Int) -> Int { ((self % n) + n) % n }
}
