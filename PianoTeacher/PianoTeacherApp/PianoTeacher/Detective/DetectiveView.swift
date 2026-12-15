import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// Ear Detective: the buddy plays a tune the kid knows, with no music on
/// screen. The kid works it out on the piano, one note at a time, with
/// "warmer / colder" clues. Playing by ear joins the ear to the fingers.
struct DetectiveView: View {
    @Binding var path: [Route]
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query private var results: [LessonResult]

    @State private var rank: EarDetective.Rank?
    @State private var current: EarDetective.Case?
    @State private var found = 0
    @State private var wrong = 0
    @State private var hints = 0
    @State private var hinted: Int?
    @State private var heardWrong: Set<Int> = []
    @State private var line = ""
    @State private var demoTask: Task<Void, Never>?
    @State private var demoing = false
    @State private var solved = false
    @State private var gaveUp = false
    @State private var startedAt = Date()

    private var solvedIDs: Set<String> {
        Set(results.filter { player.owns($0.profileID) && $0.mode == "detective" && $0.stars > 0 }.map(\.lessonID))
    }

    var body: some View {
        Group {
            if let current { game(current) } else { chooser }
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Ear Detective")
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; ear.acquire() }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            demoTask?.cancel()
            ear.cancelDemo()
            ear.release()
        }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
        .countsAsPractice("detective")
    }

    // MARK: Choosing a rank

    private var chooser: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("🕵️ Ear Detective").font(.display(56))
                Text("\(player.buddy.name) plays a mystery tune. No music, no lit keys. Can you find it on the piano by ear?")
                    .font(.title3.weight(.semibold)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack(alignment: .top, spacing: 16) {
                Pip(mood: .cheering, size: 120)
                SpeechBubble(text: "Every great musician can play by ear. Let's train yours! Cases solved so far: \(solvedIDs.count).")
                    .font(.title3)
            }
            GlassGroup(spacing: 20) {
                HStack(spacing: 20) {
                    ForEach(EarDetective.Rank.allCases) { r in
                        let all = EarDetective.cases(r)
                        let done = all.filter { solvedIDs.contains($0.id) }.count
                        Button { start(r) } label: {
                            VStack(spacing: 10) {
                                Text(r == .rookie ? "🔎" : (r == .detective ? "🕵️" : "🎩")).font(.system(size: 54))
                                Text(r.title).font(.display(30))
                                Text(r.detail).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Text("\(done) of \(all.count) solved").font(.headline).foregroundStyle(.orange)
                            }
                            .frame(maxWidth: .infinity).padding(22)
                        }
                        .buttonStyle(.plain)
                        .glassPanel(cornerRadius: 28, tint: player.tint)
                        .voiceButton(r.title) { start(r) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Solving a case

    private func game(_ c: EarDetective.Case) -> some View {
        VStack(spacing: 18) {
            HStack(spacing: 16) {
                EarIndicator()
                Text("Case: \(solved || gaveUp ? c.title : "???")").font(.display(32))
                Spacer()
                Text("\(c.rank.title) · \(found)/\(c.notes.count)").font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 8).glassCapsule()
            }
            HStack(alignment: .top, spacing: 16) {
                Pip(mood: solved ? .cheering : (demoing ? .dancing : (heardWrong.isEmpty ? .listening : .oops)), size: 110)
                SpeechBubble(text: line).font(.title3)
                Spacer()
            }
            // The tune so far: found notes named, the rest hidden.
            HStack(spacing: 12) {
                ForEach(Array(c.notes.enumerated()), id: \.offset) { i, n in
                    let shown = i < found || solved || gaveUp
                    VStack(spacing: 4) {
                        Text(shown ? name(n) : "?").font(.display(30))
                        Image(systemName: i < found ? "checkmark.circle.fill" : (i == found && !solved && !gaveUp ? "magnifyingglass" : "circle"))
                            .foregroundStyle(i < found ? Color.green : Color.secondary)
                    }
                    .frame(width: 74, height: 90)
                    .glassPanel(cornerRadius: 18, tint: i < found ? .green : (i == found ? player.tint : .clear))
                    .scaleEffect(i == found && !solved ? 1.06 : 1)
                    .animation(.spring(duration: 0.3, bounce: 0.4), value: found)
                }
            }
            .frame(maxHeight: .infinity)

            PianoKeyboardView(range: range(c), expected: hintKeys(c), correct: Set(c.notes.prefix(found)),
                              wrong: heardWrong, showNames: true)
                .frame(height: 130)
                .keyboardTray()

            HStack(spacing: 14) {
                if solved || gaveUp {
                    Button("Next case", systemImage: "arrow.right") { start(c.rank) }
                        .glassButton(prominent: true, tint: .green)
                        .voiceButton("Next case") { start(c.rank) }
                    Button("Play the song", systemImage: "music.note") { path.append(.learn(c.lessonID)) }
                        .glassButton()
                        .voiceButton("Play the song") { path.append(.learn(c.lessonID)) }
                    Button("Change rank", systemImage: "list.bullet") { current = nil; ear.expect([]) }
                        .glassButton()
                } else {
                    Button("Hear it again", systemImage: "speaker.wave.2.fill") { playTune(c) }
                        .glassButton(prominent: true, tint: player.tint)
                        .disabled(demoing)
                        .voiceButton("Hear it again", enabled: !demoing) { playTune(c) }
                    Button("Hint", systemImage: "lightbulb.fill") { hint(c) }
                        .glassButton(tint: .yellow)
                        .disabled(demoing)
                        .voiceButton("Hint", enabled: !demoing) { hint(c) }
                    Button("Show me", systemImage: "eye") { reveal(c) }
                        .glassButton()
                        .voiceButton("Show me") { reveal(c) }
                }
            }
        }
        .overlay {
            ConfettiBurst(trigger: solved ? 1 : 0).allowsHitTesting(false)
        }
    }

    // MARK: Flow

    private func start(_ r: EarDetective.Rank) {
        let seed = "\(Date().timeIntervalSince1970)"
        guard let c = EarDetective.next(r, solved: solvedIDs, seed: seed) else { return }
        rank = r
        current = c
        found = 0; wrong = 0; hints = 0; hinted = nil
        heardWrong = []; solved = false; gaveUp = false; startedAt = Date()
        line = "Listen closely… Here's the mystery tune."
        playTune(c, intro: true)
    }

    /// One demo at a time: a new one (or leaving the screen) cancels the last,
    /// so an old tune can't finish later and take over what the ear listens for.
    private func runDemo(_ notes: [DemoNote], after: @escaping () -> Void) {
        demoTask?.cancel()
        ear.cancelDemo()
        demoing = true
        ear.expect([])
        demoTask = Task {
            await ear.demo(notes, then: [])
            guard !Task.isCancelled else { return }
            demoing = false
            after()
        }
    }

    private func playTune(_ c: EarDetective.Case, intro: Bool = false) {
        runDemo(Teacher.demo(of: c.lesson, tempoScale: 0.8)) {
            line = intro
                ? "It starts on \(name(c.notes[0])). Find that, then work out the rest by ear!"
                : "Sing it in your head, then find the next note."
            listen(c)
        }
    }

    private func hint(_ c: EarDetective.Case) {
        guard found < c.notes.count else { return }
        hints += 1
        hinted = c.notes[found]
        runDemo([DemoNote(midi: c.notes[found], start: 0, duration: 0.8, step: 0)]) {
            line = "That's the next note. It's lit up: play it!"
            listen(c)
        }
    }

    private func reveal(_ c: EarDetective.Case) {
        gaveUp = true
        ear.expect([])
        line = "It was \(c.title)! Listen once more, then try another case."
        runDemo(Teacher.demo(of: c.lesson, tempoScale: 0.8)) {}
    }

    private func listen(_ c: EarDetective.Case) {
        guard !solved, !gaveUp, found < c.notes.count else { return }
        ear.expect([c.notes[found]])
    }

    private func handle(_ verdict: Verdict?) {
        guard let verdict, let c = current, !solved, !gaveUp, !demoing, found < c.notes.count else { return }
        let target = c.notes[found]
        if verdict.matched.contains(target) {
            found += 1
            heardWrong = []
            hinted = nil
            if found == c.notes.count {
                solved = true
                ear.expect([])
                save(c)
                line = "Case closed! It's \(c.title)! 🎉 \(player.buddy.cheer)"
                return
            }
            line = ["Yes! Next note?", "Got it! Keep going.", "That's the one! What comes next?"][found % 3]
            listen(c)
        } else if let heard = verdict.wrong.first {
            wrong += 1
            heardWrong = verdict.wrong
            line = EarDetective.clue(heard: heard, target: target)
            listen(c)
        }
    }

    private func save(_ c: EarDetective.Case) {
        let stars = EarDetective.stars(wrong: wrong, hints: hints, length: c.notes.count)
        let result = LessonResult(lessonID: c.id, playedAt: Date(), stars: stars,
                                  accuracy: Double(c.notes.count) / Double(c.notes.count + wrong),
                                  wrongAttempts: wrong, seconds: Date().timeIntervalSince(startedAt),
                                  profileID: player.currentID, mode: "detective",
                                  xp: EarDetective.xpPerNote * c.notes.count)
        modelContext.insert(result)
        try? modelContext.save()
    }

    // MARK: Drawing helpers

    private func hintKeys(_ c: EarDetective.Case) -> Set<Int> {
        if let hinted { return [hinted] }
        return found == 0 && !gaveUp ? [c.notes[0]] : []
    }

    private func name(_ midi: Int) -> String {
        Piano.name(midi).replacingOccurrences(of: "#", with: "♯")
    }

    private func range(_ c: EarDetective.Case) -> ClosedRange<Int> {
        var lo = (c.notes.min() ?? 60) - 7
        var hi = (c.notes.max() ?? 72) + 7
        while Piano.isBlack(lo) { lo -= 1 }
        while Piano.isBlack(hi) { hi += 1 }
        return lo...hi
    }
}
