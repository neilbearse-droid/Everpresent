import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// A lesson with Pip: a short run of challenges. Pip demonstrates through
/// the speaker (keys light up as it plays), then listens while the kid plays
/// it back on the real piano. Wrong notes never end the lesson; they only
/// cost a little XP.
struct TeacherView: View {
    let lesson: Lesson
    var onNext: ((String) -> Void)?

    @Environment(EarSession.self) private var ear
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerState.self) private var player
    @AppStorage("showHelpers") private var showHelpers = true
    @Query private var results: [LessonResult]

    @State private var run: TeacherRun
    @State private var wait: WaitModeSession?
    @State private var phase: Phase = .intro
    @State private var line = ""
    @State private var mood: Pip.Mood = .talking
    @State private var heardWrong: Set<Int> = []
    @State private var pickedWrong: Int?
    @State private var mistakesHere = 0
    @State private var revealed = false
    /// Where the hands should be for the current challenge, and where they
    /// were last told to go (so the buddy only speaks up when they move).
    @State private var hands: [HandPosition] = []
    @State private var toldHands: [HandPosition]? = nil
    @State private var lastXP = 0
    @State private var counter = 0
    @State private var startedAt = Date()
    @State private var showFinish = false
    @State private var demoNotes: [DemoNote] = []
    @State private var flow: Task<Void, Never>?
    @State private var showIntro = true
    @State private var sparkNotes: Set<Int> = []
    @State private var sparkSerial = 0
    @State private var flyXP: Int?
    @State private var flySerial = 0
    /// Rewards found when the lesson ended.
    @State private var unlockedItems: [WardrobeItem] = []
    @State private var chestUnit: Int?
    @AppStorage("victoryChimes") private var chimes = true
    /// Rhythm echo: when each tap was heard (ear clock).
    @State private var taps: [Double] = []
    @State private var tapTimer: Task<Void, Never>?
    /// Improvise: notes heard since Pip's question, and where the ear's
    /// note list stood when listening began.
    @State private var improvNotes: [Int] = []
    @State private var improvSince: Double = -.infinity
    /// Spot practice: run-throughs done so far.
    @State private var repeatsDone = 0
    /// Steps that went wrong in this challenge (for spot practice).
    @State private var trouble = TroubleSpots()
    /// Where notes went wrong in this lesson (for Fix-it missions).
    @State private var slips: [FixIt.Spot] = []
    /// Pattern Coach: what was heard instead at each step of the current
    /// phrase, and every finished phrase's attempts, saved with the lesson.
    @State private var heardAt: [Int: Set<Int>] = [:]
    @State private var skillAttempts: [SkillAttempt] = []
    // Game stats for quests and badges.
    @State private var earFirstTry = 0
    @State private var greatRhythms = 0
    @State private var duets = 0
    @State private var spotDrills = 0
    @State private var rewards = GameRewards()
    /// A composer card collected by this lesson.
    @State private var newStory: MusicStory?
    @Query private var logs: [PracticeLog]

    enum Phase: Equatable { case intro, demonstrating, listening, choosing, correct }

    private let nextLessonID: String?
    /// The Studio's own drills bring their challenges; lessons make theirs.
    private let custom: [Challenge]?

    init(lesson: Lesson, challenges: [Challenge]? = nil, onNext: ((String) -> Void)? = nil) {
        self.lesson = lesson
        self.onNext = onNext
        self.custom = challenges
        _run = State(initialValue: challenges.map { TeacherRun(lesson: lesson, challenges: $0) } ?? TeacherRun(lesson: lesson))
        let all = LessonLibrary.all
        if challenges == nil, let i = all.firstIndex(where: { $0.id == lesson.id }), i + 1 < all.count {
            nextLessonID = all[i + 1].id
        } else {
            nextLessonID = nil
        }
    }

    var body: some View {
        // While Pip plays, redraw often so keys and notes light in time.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: phase != .demonstrating)) { _ in
            VStack(spacing: 18) {
                topBar
                MicStatusBanner()
                HStack(alignment: .bottom, spacing: 24) {
                    teacherColumn.frame(width: 300)
                    challengeArea.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
                bottomArea
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .screenBackground(player.tint)
        .toolbar(.hidden, for: .navigationBar)
        .overlay {
            if let flyXP {
                FlyingXP(amount: flyXP).id(flySerial)
            }
        }
        .overlay {
            if showIntro {
                LessonIntro(lesson: lesson, challenges: run.challenges.count) {
                    withAnimation(.spring(duration: 0.45)) { showIntro = false }
                    begin()
                }
                .transition(.opacity.combined(with: .scale(scale: 1.04)))
            }
        }
        .overlay {
            if showFinish {
                TeacherFinishView(run: run, xpToday: xpToday, hasNext: nextLessonID != nil,
                                  unlocked: unlockedItems, chestUnit: chestUnit, rewards: rewards, newStory: newStory,
                                  openChest: openChest,
                                  again: restart,
                                  next: { if let nextLessonID { onNext?(nextLessonID) } },
                                  done: { dismiss() })
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(.spring(duration: 0.4), value: showFinish)
        .animation(.spring(duration: 0.35), value: phase)
        .onAppear {
            ear.acquire()
            startedAt = Date()
        }
        .onDisappear {
            flow?.cancel()
            tapTimer?.cancel()
            // Finished, but left before the celebration: keep the result.
            if run.isFinished && !didSave { save() }
            ear.cancelDemo()
            ear.release()
        }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
        .onChange(of: ear.recentNotes) { heardNotes() }
        .countsAsPractice("teach")
    }

    // MARK: - Layout

    private var topBar: some View {
        HStack(spacing: 18) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.title2.bold()).frame(width: 52, height: 52)
                    .glassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave lesson")
            EarIndicator()
            GlassProgress(value: run.progress, tint: run.combo >= 3 ? .orange : .green)
            if run.combo >= 2 {
                Label("\(run.combo) in a row", systemImage: "flame.fill")
                    .font(.title3.bold())
                    .foregroundStyle(.orange)
                    .symbolEffect(.bounce, value: run.combo)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .glassCapsule(tint: .orange.opacity(0.4))
                    .transition(.scale.combined(with: .opacity))
            }
            Label("\(run.xpEarned.reduce(0, +)) XP", systemImage: "bolt.fill")
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(.yellow)
                .contentTransition(.numericText())
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassCapsule()
                .animation(.spring, value: run.xpEarned)
        }
        .padding(.top, 12)
        .animation(.spring(duration: 0.4, bounce: 0.4), value: run.combo)
    }

    private var teacherColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            if !line.isEmpty {
                SpeechBubble(text: line, tint: phase == .correct ? .green : (heardWrong.isEmpty && pickedWrong == nil ? nil : .orange))
            }
            Pip(mood: mood, size: 190)
                .padding(.leading, 30)
                .onTapGesture { if run.current?.demonstratesFirst == true, phase == .listening { replay() } }
        }
    }

    @ViewBuilder
    private var challengeArea: some View {
        if let c = onScreen {
            VStack(spacing: 16) {
                HStack {
                    Label(title(for: c.kind), systemImage: symbol(for: c.kind))
                        .font(.headline.weight(.heavy))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Spacer()
                }
                switch c.kind {
                case .whichNote:
                    whichNoteCard(c)
                case .nameNote:
                    nameNoteCard(c)
                case .findNote:
                    bigNote(c)
                case .rhythmEcho:
                    rhythmCard(c)
                case .improvise:
                    improvCard(c)
                case .playAny:
                    anyKeyCard(c)
                case .copyByEar:
                    earCard(c)
                case .explain:
                    explainCard(c)
                case .quiz:
                    quizCard(c)
                case .story:
                    if let story = MusicHistory.story(c.storyID ?? "") {
                        StoryCardView(story: story) { if phase == .choosing { succeed(c) } }
                    }
                default:
                    ScoreView(layout: ScoreLayout(lesson: c.phrase), states: scoreStates(c),
                              focusEvent: focus(c))
                        .scorePaper()
                        .frame(maxHeight: .infinity)
                        .opacity(c.kind == .listenAndCopy && phase == .demonstrating ? 0.85 : 1)
                }
            }
            .id(c.id)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
        } else {
            Color.clear
        }
    }

    /// Rhythm echo: one dot per tap; dots fill as the kid taps.
    private func rhythmCard(_ c: Challenge) -> some View {
        let n = c.rhythm.count
        let lit = phase == .demonstrating ? (demoStepNow().map { $0 + 1 } ?? 0) : taps.count
        let first = c.rhythm.first ?? 0
        let span = max(0.5, (c.rhythm.last ?? 1) - first)
        return VStack(spacing: 28) {
            Image(systemName: phase == .demonstrating ? "metronome.fill" : "hand.tap.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, value: lit)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25)).frame(height: 6)
                    ForEach(0..<n, id: \.self) { i in
                        let x = CGFloat((c.rhythm[i] - first) / span) * (geo.size.width - 44)
                        Circle()
                            .fill(i < lit ? Color.orange : Color.white.opacity(0.35))
                            .frame(width: 44, height: 44)
                            .overlay(Circle().stroke(.white.opacity(0.6), lineWidth: 2))
                            .scaleEffect(i == lit - 1 ? 1.2 : 1)
                            .offset(x: x)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 60)
            .padding(.horizontal, 30)
            Text(phase == .demonstrating ? "Listen to the beat…"
                 : "Tap it back on \(c.answer.map(name) ?? "the key"). The dots show where the taps go.")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .animation(.spring(duration: 0.25), value: lit)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(cornerRadius: 32)
    }

    /// Improvise: the notes the kid has played so far float as bubbles.
    private func improvCard(_ c: Challenge) -> some View {
        VStack(spacing: 24) {
            Image(systemName: phase == .demonstrating ? "questionmark.bubble.fill" : "music.quarternote.3")
                .font(.system(size: 60))
                .foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, isActive: phase == .demonstrating)
            Text(phase == .demonstrating ? "\(player.buddy.name)'s question…" : "Your answer: anything you like, then finish on \(c.answer.map(letter) ?? "home").")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                ForEach(Array(improvNotes.suffix(10).enumerated()), id: \.offset) { _, m in
                    Text(letter(m))
                        .font(.title2.bold())
                        .frame(width: 52, height: 52)
                        .glassCapsule(tint: c.answer.map { (m - $0) % 12 == 0 } == true ? Color.green : Color.purple)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(height: 60)
            .animation(.spring(duration: 0.3, bounce: 0.5), value: improvNotes.count)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(cornerRadius: 32)
    }

    /// Play any key: a big friendly hand, and the key that was heard.
    private func anyKeyCard(_ c: Challenge) -> some View {
        VStack(spacing: 22) {
            Image(systemName: phase == .correct ? "hand.thumbsup.fill" : "hand.point.down.fill")
                .font(.system(size: 80))
                .foregroundStyle(phase == .correct ? Color.green : Color.accentColor)
                .symbolEffect(.bounce, options: .repeating.speed(0.4), isActive: phase == .listening)
            Text(c.prompt)
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let m = improvNotes.last {
                Text(Piano.isBlack(m) ? "Black key" : (m < 48 ? "Low" : (m > 72 ? "High" : "Middle")))
                    .font(.title3.weight(.heavy))
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .glassCapsule(tint: phase == .correct ? .green : .orange)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(cornerRadius: 32)
        .animation(.spring(duration: 0.35, bounce: 0.4), value: improvNotes)
    }

    /// Copy by ear: no notation, just a row of dots for the notes to find.
    private func earCard(_ c: Challenge) -> some View {
        let total = wait?.steps.count ?? 0
        let done = phase == .demonstrating ? (demoStepNow().map { $0 + 1 } ?? 0)
                 : phase == .correct ? total : (wait?.current ?? 0)
        return VStack(spacing: 26) {
            Image(systemName: phase == .demonstrating ? "ear.and.waveform" : "ear.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, isActive: phase == .demonstrating)
            HStack(spacing: 12) {
                ForEach(0..<total, id: \.self) { i in
                    Circle()
                        .fill(i < done ? (phase == .demonstrating ? Color.yellow : Color.green) : Color.white.opacity(0.35))
                        .frame(width: 30, height: 30)
                        .overlay(Circle().stroke(.white.opacity(0.6), lineWidth: 2))
                        .scaleEffect(i == done - 1 ? 1.15 : 1)
                }
            }
            Text(phase == .demonstrating ? "Listen closely…" : "Play it back by ear. No peeking at music!")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .animation(.spring(duration: 0.25), value: done)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(cornerRadius: 32)
    }

    /// A new idea: shown on the keys, the staff or as a rhythm.
    @ViewBuilder
    private func explainCard(_ c: Challenge) -> some View {
        VStack(spacing: 22) {
            switch c.show {
            case .keys(let keys):
                let lo = max(21, (keys.min() ?? 60) - 5), hi = min(108, (keys.max() ?? 72) + 5)
                PianoKeyboardView(range: explainRange(lo, hi),
                                  expected: phase == .demonstrating ? demoKeysNow() : Set(keys),
                                  correct: [], wrong: [], showNames: true)
                    .frame(height: 170)
                    .keyboardTray()
            case .staff:
                ScoreView(layout: ScoreLayout(lesson: c.phrase), states: [:], focusEvent: nil)
                    .scorePaper()
                    .frame(maxHeight: 260)
            case .rhythm:
                rhythmCard(c)
            case .nothing:
                Image(systemName: "lightbulb.max.fill")
                    .font(.system(size: 110))
                    .foregroundStyle(.yellow)
                    .symbolEffect(.bounce, value: c.id)
                    .frame(maxHeight: .infinity)
            }
            HStack(spacing: 16) {
                if c.show != .nothing {
                    Button("Hear it", systemImage: "speaker.wave.2.fill") { explainAgain(c) }
                        .glassButton()
                        .disabled(phase == .demonstrating)
                }
                Spacer()
                Button {
                    succeed(c)
                } label: {
                    Label("Got it", systemImage: "checkmark")
                        .font(.display(28))
                        .padding(.horizontal, 18)
                }
                .glassButton(prominent: true, tint: .green)
                .controlSize(.extraLarge)
                .disabled(phase != .choosing)
                .voiceButton("Got it", enabled: phase == .choosing) { succeed(c) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func explainRange(_ lo: Int, _ hi: Int) -> ClosedRange<Int> {
        var lo = lo, hi = max(hi, lo + 14)
        while Piano.isBlack(lo) { lo -= 1 }
        while Piano.isBlack(hi) { hi += 1 }
        return lo...hi
    }

    /// A quick question: tap the answer.
    private func quizCard(_ c: Challenge) -> some View {
        VStack(spacing: 18) {
            Text(c.prompt)
                .font(.display(40))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
                .frame(maxHeight: .infinity)
            HStack(spacing: 18) {
                ForEach(Array(c.options.enumerated()), id: \.offset) { i, option in
                    let right = i == c.answer
                    Button {
                        choose(i, in: c)
                    } label: {
                        Text(option)
                            .font(.display(32))
                            .minimumScaleFactor(0.6)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, minHeight: 96)
                            .padding(.horizontal, 10)
                    }
                    .buttonStyle(PressScale())
                    .glassPanel(cornerRadius: 26,
                                tint: phase == .correct && right ? .green : (pickedWrong == i ? .orange : nil),
                                interactive: true)
                    .modifier(Shake(amount: pickedWrong == i ? 1 : 0))
                    .disabled(phase == .correct)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func whichNoteCard(_ c: Challenge) -> some View {
        VStack(spacing: 22) {
            Image(systemName: phase == .demonstrating ? "speaker.wave.3.fill" : "ear.fill")
                .font(.system(size: 96, weight: .bold))
                .foregroundStyle(player.tint.gradient)
                .symbolEffect(.variableColor.iterative, isActive: phase == .demonstrating)
                .symbolEffect(.bounce, value: phase == .correct)
            Text(phase == .demonstrating ? "Listen…" : "Which glowing key was it? Play it on your piano.")
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            if phase == .listening {
                Button("Play it again", systemImage: "arrow.counterclockwise", action: replay)
                    .glassButton()
                    .font(.title3.bold())
                    .voiceButton("Play it again", action: replay)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(cornerRadius: 32)
    }

    /// One note or chord, drawn big in the middle of the staff.
    private func bigNote(_ c: Challenge) -> some View {
        let notes = wait?.steps.first?.notes.sorted() ?? []
        let mark: NoteMark = phase == .correct ? .correct : (heardWrong.isEmpty ? .normal : .wrong)
        return GrandStaffView(chords: [notes.map { StaffNote(midi: $0, mark: mark, preferFlat: lesson.keySignature < 0) }],
                              maxSpace: 34)
            .padding(.horizontal, 40)
            .scorePaper()
            .frame(maxHeight: .infinity)
            .scaleEffect(phase == .correct ? 1.03 : 1)
    }

    private func nameNoteCard(_ c: Challenge) -> some View {
        let mark: NoteMark = phase == .correct ? .correct : (pickedWrong != nil ? .wrong : .normal)
        return HStack(spacing: 28) {
            GrandStaffView(chords: [[StaffNote(midi: c.answer ?? 60, mark: mark, preferFlat: lesson.keySignature < 0)]],
                           maxSpace: 30)
                .padding(.horizontal, 30)
                .scorePaper()
                .frame(maxWidth: 460)
            VStack(spacing: 18) {
                ForEach(c.choices, id: \.self) { m in
                    let right = m == c.answer
                    Button {
                        choose(m, in: c)
                    } label: {
                        Text(letter(m))
                            .font(.display(46))
                            .frame(maxWidth: .infinity, minHeight: 84)
                    }
                    .buttonStyle(PressScale())
                    .glassPanel(cornerRadius: 26,
                                tint: phase == .correct && right ? .green : (pickedWrong == m ? .orange : nil),
                                interactive: true)
                    .modifier(Shake(amount: pickedWrong == m ? 1 : 0))
                    .disabled(phase == .correct)
                }
            }
            .frame(maxWidth: 300)
        }
        .frame(maxHeight: .infinity)
    }

    private var bottomArea: some View {
        VStack(spacing: 14) {
            if let c = onScreen, c.listens {
                PianoKeyboardView(range: keyboardRange,
                                  expected: litKeys(c),
                                  correct: phase == .correct ? (wait?.steps.last?.notes ?? []) : [],
                                  wrong: heardWrong,
                                  showNames: showHelpers,
                                  fingers: fingerKeys)
                    .frame(height: 118)
                    .overlay {
                        KeySparks(range: keyboardRange, notes: sparkNotes, trigger: sparkSerial)
                    }
                    .keyboardTray()
                    .overlay(alignment: .topTrailing) {
                        if phase == .demonstrating {
                            Label("\(player.buddy.name) is playing", systemImage: "speaker.wave.2.fill")
                                .font(.headline)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .glassCapsule(tint: .yellow)
                                .offset(x: -14, y: -20)
                        }
                    }
            }
            HStack(spacing: 16) {
                if let c = onScreen, c.listens, phase == .listening {
                    if c.demonstratesFirst {
                        Button("Hear it again", systemImage: "speaker.wave.2.fill", action: replay)
                            .glassButton()
                            .voiceButton("Hear it again", action: replay)
                    }
                    Button("Show me", systemImage: "lightbulb.fill", action: showMe)
                        .glassButton(tint: .yellow)
                        .voiceButton("Show me", action: showMe)
                    Spacer()
                    Toggle(isOn: $showHelpers) { Text("Note names") }
                        .fixedSize()
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .glassCapsule()
                } else if phase == .correct {
                    Label(lastXP > 0 ? "+\(lastXP) XP" : "Done", systemImage: "bolt.fill")
                        .font(.title2.bold())
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 22).padding(.vertical, 12)
                        .glassCapsule(tint: .green)
                        .transition(.scale.combined(with: .opacity))
                    Spacer()
                } else {
                    Spacer()
                }
            }
            .font(.title3.bold())
            .frame(height: 56)
        }
    }

    // MARK: - What to show

    private func title(for kind: Challenge.Kind) -> String {
        switch kind {
        case .findNote: "Find it"
        case .explain: "New idea"
        case .story: "Story time"
        case .quiz: "Quick question"
        case .rhythmEcho: "Rhythm echo"
        case .copyByEar: "Copy by ear"
        case .putTogether: "Put it together"
        case .improvise: "Duet"
        case .playAny: "Your turn"
        case .spotPractice: "Tricky bit"
        case .listenAndCopy: "Listen and copy"
        case .whichNote: "Ear training"
        case .nameNote: "Name the note"
        case .readAndPlay: "Read and play"
        }
    }

    private func symbol(for kind: Challenge.Kind) -> String {
        switch kind {
        case .findNote: "scope"
        case .explain: "lightbulb.fill"
        case .story: "book.fill"
        case .quiz: "questionmark.bubble.fill"
        case .rhythmEcho: "metronome"
        case .copyByEar: "ear.and.waveform"
        case .putTogether: "link"
        case .improvise: "music.quarternote.3"
        case .playAny: "hand.point.up.left.fill"
        case .spotPractice: "scope"
        case .listenAndCopy: "repeat"
        case .whichNote: "ear"
        case .nameNote: "textformat.abc"
        case .readAndPlay: "music.note.list"
        }
    }

    /// Keys glowing on the on-screen keyboard.
    private func litKeys(_ c: Challenge) -> Set<Int> {
        if c.kind == .whichNote {
            // The candidates glow; the answer only after "Show me".
            if revealed, let a = c.answer { return [a] }
            return Set(c.choices)
        }
        if phase == .demonstrating {
            // By ear means by ear: the keys stay dark while the buddy plays,
            // unless the kid asked to be shown.
            if c.kind == .copyByEar && !revealed { return [] }
            return demoKeysNow()
        }
        guard phase == .listening else { return [] }
        if c.kind == .rhythmEcho { return c.answer.map { [$0] } ?? [] }
        if c.kind == .improvise { return Set(c.choices) }
        if c.kind == .playAny { return revealed || mistakesHere >= 2 ? Set(c.choices) : [] }
        guard let wait else { return [] }
        // By ear: no lit keys until the kid asks or gets stuck.
        if c.kind == .copyByEar { return revealed || mistakesHere >= 2 ? wait.expected : [] }
        // Helpers on: always show the next keys. Off: only after a
        // couple of misses or "Show me".
        if showHelpers || revealed || mistakesHere >= 2 || c.kind == .findNote || c.followKeys { return wait.expected }
        return []
    }

    /// The demo notes sounding right now.
    private func demoKeysNow() -> Set<Int> {
        guard let started = ear.demoStartedAt else { return [] }
        let t = Date().timeIntervalSince(started)
        return Set(demoNotes.filter { t >= $0.start && t < $0.start + $0.duration }.map(\.midi))
    }

    private func scoreStates(_ c: Challenge) -> [Int: EventState] {
        guard let wait else { return [:] }
        var out: [Int: EventState] = [:]
        let current = phase == .demonstrating ? demoStepNow() : wait.current
        for (i, step) in wait.steps.enumerated() {
            let state: EventState
            if phase == .demonstrating {
                guard let current, i <= current else { continue }
                state = i == current ? .current : .done
            } else if wait.isFinished || i < wait.current { state = .done }
            else if i == wait.current { state = heardWrong.isEmpty ? .current : .wrong }
            else { continue }
            for e in step.eventIndexes { out[e] = state }
        }
        return out
    }

    private func demoStepNow() -> Int? {
        guard let started = ear.demoStartedAt else { return nil }
        let t = Date().timeIntervalSince(started)
        return demoNotes.filter { t >= $0.start }.map(\.step).max()
    }

    private func focus(_ c: Challenge) -> Int? {
        guard let wait else { return nil }
        let step = phase == .demonstrating ? (demoStepNow() ?? 0) : wait.current
        return wait.steps.indices.contains(step) ? wait.steps[step].eventIndexes.first : nil
    }

    private var keyboardRange: ClosedRange<Int> {
        // Play any key: show a stretch of keys (e.g. the low end) only
        // when it is one run of keys, not every black key on the piano.
        var choices = onScreen?.choices ?? []
        if onScreen?.kind == .playAny {
            let ok = !choices.isEmpty && (choices.max()! - choices.min()! + 1 == choices.count)
            choices = ok ? choices.filter { (36...96).contains($0) } : []
        }
        let notes = lesson.events.flatMap(\.notes) + choices + hands.flatMap(\.keys)
        var lo = (notes.min() ?? 60) - 4
        var hi = (notes.max() ?? 72) + 4
        if hi - lo < 24 { let pad = (24 - (hi - lo)) / 2; lo -= pad; hi += pad }
        while Piano.isBlack(lo) { lo -= 1 }
        while Piano.isBlack(hi) { hi += 1 }
        return lo...hi
    }

    private func letter(_ m: Int) -> String {
        Teacher.letter(m, preferFlats: lesson.keySignature < 0)
            .replacingOccurrences(of: "#", with: "♯")
            .replacingOccurrences(of: "b", with: "♭")
    }

    private func name(_ m: Int) -> String {
        Piano.name(m, preferFlats: lesson.keySignature < 0)
            .replacingOccurrences(of: "#", with: "♯")
            .replacingOccurrences(of: "b", with: "♭")
    }

    private var xpToday: Int {
        DailyXP.today(results, owner: player.owns)
    }

    // MARK: - Flow

    /// The challenge on screen. While a right answer is being celebrated
    /// the run has already moved on, but the screen must keep showing the
    /// question just answered: drawing the next one in its "correct" state
    /// would light up its answer before the kid has seen it.
    private var onScreen: Challenge? {
        phase == .correct ? (justDone ?? run.current) : run.current
    }

    private func begin() {
        guard let c = run.current else { finish(); return }
        justDone = nil
        heardWrong = []
        pickedWrong = nil
        mistakesHere = 0
        revealed = false
        taps = []
        tapTimer?.cancel()
        improvNotes = []
        repeatsDone = 0
        trouble = TroubleSpots()
        heardAt = [:]
        wait = c.usesWaitMode || c.kind == .rhythmEcho ? WaitModeSession(lesson: c.phrase) : nil
        ear.expect([])
        switch c.kind {
        case .quiz: line = c.storyID != nil ? "Remember the story? Tap your answer." : "Quick question! Tap your answer."
        case .story: line = "Story time! Who made this music?"
        default: line = c.prompt
        }
        let handsSaid = handCue(c)
        mood = .talking
        phase = .intro
        flow?.cancel()
        flow = Task {
            // Extra time to read the hand position and get the hands there.
            try? await Task.sleep(for: .seconds(handsSaid ? 4.0 : 1.6))
            guard !Task.isCancelled else { return }
            if c.demonstratesFirst {
                await demonstrate(c)
                guard !Task.isCancelled else { return }
            } else if c.kind == .explain, c.show != .nothing {
                await demonstrate(c, notes: Teacher.demo(explaining: c, tempo: lesson.tempo))
                guard !Task.isCancelled else { return }
            }
            startListening(c)
        }
    }

    /// Hand position: work out where the hands go for this challenge and,
    /// the first time or when they need to move, put it in the buddy's line.
    @discardableResult
    private func handCue(_ c: Challenge) -> Bool {
        let plays: Set<Challenge.Kind> = [.findNote, .copyByEar, .listenAndCopy, .putTogether, .spotPractice, .readAndPlay, .rhythmEcho]
        // Hand positions come after finger numbers are taught.
        let fingersOrder = LessonLibrary.all.first { $0.id == "learn-finger-numbers" }?.order ?? 0
        guard plays.contains(c.kind), !c.phrase.events.isEmpty, lesson.order >= fingersOrder else { hands = []; return false }
        let now = HandPosition.start(of: c.phrase)
        hands = now
        guard !now.isEmpty, now != toldHands else { return false }
        // Only mention hands that changed (or both, the first time).
        let changed = toldHands == nil ? now : now.filter { p in !(toldHands ?? []).contains(p) }
        if let say = HandPosition.instruction(changed) {
            line = (toldHands == nil ? "Hands ready! " : "Move your hand! ") + say + " " + line
            toldHands = now
            return true
        }
        toldHands = now
        return false
    }

    /// Finger numbers on the keyboard: while getting ready, or whenever
    /// helpers are on.
    private var fingerKeys: [Int: Int] {
        guard phase == .intro || showHelpers else { return [:] }
        var out: [Int: Int] = [:]
        for h in hands { for (i, k) in h.keys.enumerated() { out[k] = i + 1 } }
        return out
    }

    private func explainAgain(_ c: Challenge) {
        flow?.cancel()
        flow = Task {
            await demonstrate(c, notes: Teacher.demo(explaining: c, tempo: lesson.tempo))
            guard !Task.isCancelled else { return }
            startListening(c)
        }
    }

    /// Pip plays the challenge through the speaker.
    private func demonstrate(_ c: Challenge, notes: [DemoNote]? = nil) async {
        let notes = notes ?? (c.kind == .rhythmEcho
            ? Teacher.demo(rhythm: c.rhythm, key: c.answer ?? 60, tempo: lesson.tempo)
            : Teacher.demo(of: c.phrase))
        demoNotes = notes
        phase = .demonstrating
        mood = .dancing
        await ear.demo(notes, then: wait?.expected ?? [], listen: c.kind != .explain)
    }

    private func startListening(_ c: Challenge) {
        if c.kind == .explain || c.kind == .quiz || c.kind == .story {
            phase = .choosing
            mood = c.kind == .quiz ? .thinking : .talking
            return
        }
        if c.kind == .nameNote {
            phase = .choosing
            mood = .thinking
            return
        }
        phase = .listening
        mood = .listening
        switch c.kind {
        case .rhythmEcho:
            taps = []
            ear.expect([c.answer ?? 60])
            line = "Your turn! Tap it back."
        case .improvise:
            improvNotes = []
            improvSince = ear.recentNotes.last?.onsetTime ?? -.infinity
            ear.expect([])
            line = "Your turn! Answer me."
        case .playAny:
            improvNotes = []
            improvSince = ear.recentNotes.last?.onsetTime ?? -.infinity
            ear.expect([])
        default:
            ear.expect(wait?.expected ?? [])
            if c.demonstratesFirst {
                line = c.kind == .whichNote ? "Your turn! Which one did I play?" : "Your turn!"
            }
        }
    }

    private func replay() {
        guard let c = run.current, phase == .listening else { return }
        flow?.cancel()
        flow = Task {
            if c.kind == .listenAndCopy, let wait, wait.current > 0 {
                // Replay from where the kid is up to.
                let rest = Teacher.demo(of: c.phrase).filter { $0.step >= wait.current }
                let shift = rest.first?.start ?? 0
                await demonstrate(c, notes: rest.map { var n = $0; n.start -= shift; return n })
            } else {
                await demonstrate(c)
            }
            guard !Task.isCancelled else { return }
            startListening(c)
        }
    }

    /// Help: Pip plays the next note(s) and lights the keys. Costs XP.
    private func showMe() {
        guard let c = run.current else { return }
        if c.kind == .playAny {
            run.noteHelp()
            revealed = true
            line = c.choices.isEmpty ? "Any key works! Press one down with your pointer finger." : "I've lit up keys you can use. Play any one of them."
            return
        }
        if c.kind == .rhythmEcho || c.kind == .improvise {
            // No single right note: just play it again, slower for rhythm.
            run.noteHelp()
            revealed = true
            line = c.kind == .rhythmEcho ? "Count along with me this time." : "Try copying my question, then end on \(c.answer.map(letter) ?? "home")."
            replay()
            return
        }
        guard let wait, let step = wait.currentStep else { return }
        run.noteHelp()
        revealed = true
        line = c.kind == .whichNote ? "It was \(name(c.answer ?? 0)). Play it!" : "Here, like this. Now you!"
        flow?.cancel()
        flow = Task {
            let notes = step.notes.sorted().map { DemoNote(midi: $0, start: 0, duration: 0.9, step: wait.current) }
            await demonstrate(c, notes: notes)
            guard !Task.isCancelled else { return }
            phase = .listening
            mood = .listening
            ear.expect(wait.expected)
        }
    }

    private func handle(_ verdict: Verdict?) {
        guard let verdict, phase == .listening, let c = run.current else { return }
        if c.kind == .rhythmEcho { tapped(verdict, in: c); return }
        guard var session = wait, c.usesWaitMode else { return }
        let stepBefore = session.current
        let outcome = session.handle(verdict)
        wait = session
        switch outcome {
        case .advanced(let from):
            heardWrong = []
            ear.expect(session.expected)
            spark(session.steps[from].notes)
        case .finished:
            heardWrong = []
            spark(session.steps.last?.notes ?? [])
            if c.kind != .whichNote && c.kind != .improvise {
                skillAttempts += SkillCoach.attempts(c.phrase, slips: heardAt)
            }
            heardAt = [:]
            if c.kind == .spotPractice, repeatsDone + 1 < c.repeats {
                // Again from the top of the tricky bit.
                repeatsDone += 1
                counter += 1
                line = Coach.spotProgress(done: repeatsDone, of: c.repeats)
                mood = .cheering
                let fresh = WaitModeSession(lesson: c.phrase)
                wait = fresh
                ear.expect(fresh.expected)
                Task {
                    try? await Task.sleep(for: .seconds(1.0))
                    if phase == .listening { mood = .listening }
                }
                return
            }
            ear.expect([])
            succeed(c)
        case .tryAgain(let heard):
            heardWrong = heard
            trouble.miss(at: stepBefore)
            heardAt[stepBefore, default: []].formUnion(heard)
            if c.usesWaitMode, let w = wait, w.steps.indices.contains(stepBefore),
               let spot = FixIt.locate(c.phrase, beat: w.steps[stepBefore].beat) { slips.append(spot) }
            mistakesHere += 1
            run.noteMistake()
            mood = .oops
            counter += 1
            var text = TeacherLines.pick(TeacherLines.tryAgain, counter)
            if showHelpers, c.kind != .whichNote {
                text = "I heard \(heard.sorted().map(name).joined(separator: " and ")). " + text
            }
            if mistakesHere == 2 { text += " I've lit up the key for you." }
            line = text
            ear.expect(session.expected)
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                if phase == .listening { mood = .listening }
            }
        case .ignored:
            break
        }
    }

    private func choose(_ m: Int, in c: Challenge) {
        guard phase == .choosing else { return }
        if m == c.answer {
            succeed(c)
        } else {
            run.noteMistake()
            mistakesHere += 1
            pickedWrong = m
            mood = .oops
            counter += 1
            if c.kind == .quiz {
                line = mistakesHere >= 2 ? "Think back to what we just learned. You've got this." : TeacherLines.pick(TeacherLines.tryAgain, counter)
            } else {
                line = mistakesHere >= 2 ? "Count up the lines and spaces from a note you know." : TeacherLines.pick(TeacherLines.tryAgain, counter)
            }
            Task {
                try? await Task.sleep(for: .seconds(0.6))
                if phase == .choosing { pickedWrong = nil; mood = .thinking }
            }
        }
    }

    private func succeed(_ c: Challenge) {
        if c.kind == .explain || c.kind == .story {
            // Reading an idea or a story: a quick, quiet step forward.
            ear.cancelDemo()
            withAnimation(.spring) {
                justDone = c
                lastXP = run.complete()
                phase = .correct
            }
            flyXP = lastXP
            flySerial += 1
            flow?.cancel()
            flow = Task {
                try? await Task.sleep(for: .seconds(0.5))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.45)) { begin() }
            }
            return
        }
        counter += 1
        let hadTrouble = mistakesHere > 0 || revealed
        switch c.kind {
        case .whichNote where !hadTrouble: earFirstTry += 1
        case .improvise: duets += 1
        case .spotPractice: spotDrills += 1
        default: break
        }
        line = TeacherLines.pick(hadTrouble ? Coach.persistence : TeacherLines.praise, counter)
        // Every fourth clean answer, the buddy's own catchphrase.
        if !hadTrouble && counter % 4 == 3 { line = player.buddy.cheer }
        if c.kind == .spotPractice { line = Coach.spotProgress(done: c.repeats, of: c.repeats) }
        if c.kind == .nameNote, let a = c.answer { line = "Yes, that's \(letter(a))! " + line }
        mood = .cheering
        withAnimation(.spring) {
            justDone = c
            lastXP = run.complete()
            phase = .correct
        }
        flyXP = lastXP
        flySerial += 1
        if run.combo >= 3 { line = "\(run.combo) in a row! " + line }
        // A step that went wrong twice or more: zoom in on it next
        // (spot practice), the way a teacher would.
        if c.kind != .spotPractice, let step = trouble.worst(),
           let spot = Teacher.spot(in: c.phrase, aroundStep: step) {
            run.insertNext(Challenge(id: 0, kind: .spotPractice, phrase: spot, choices: [], answer: nil,
                                     repeats: 3, prompt: Coach.spotIntro(repeats: 3)))
        }
        if chimes {
            // A quick rising chime. The ear is deaf while it plays.
            let up = run.combo >= 3 ? [72, 76, 79, 84] : [76, 79, 84]
            let chime = up.enumerated().map { DemoNote(midi: $0.element, start: Double($0.offset) * 0.08, duration: 0.22, step: 0) }
            Task { await ear.demo(chime, then: []) }
        }
        flow?.cancel()
        flow = Task {
            try? await Task.sleep(for: .seconds(1.7))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.45)) { begin() }
        }
    }

    /// Rhythm echo: every strike of the key is a tap. Judge once all the
    /// taps are in, or once the kid stops.
    private func tapped(_ verdict: Verdict, in c: Challenge) {
        let key = c.answer ?? 60
        if verdict.matched.contains(key) {
            taps.append(verdict.onsetTime)
            spark([key])
        }
        ear.expect([key])           // ready for the next tap
        tapTimer?.cancel()
        if taps.count >= c.rhythm.count {
            judgeRhythm(c)
        } else {
            let spb = 60 / (max(40, min(lesson.tempo, 100)) * 0.85)
            tapTimer = Task {
                try? await Task.sleep(for: .seconds(max(1.5, spb * 2.5)))
                guard !Task.isCancelled, phase == .listening else { return }
                judgeRhythm(c)
            }
        }
    }

    private func judgeRhythm(_ c: Challenge) {
        tapTimer?.cancel()
        let spb = 60 / (max(40, min(lesson.tempo, 100)) * 0.85)
        counter += 1
        guard taps.count == c.rhythm.count else {
            run.noteMistake()
            mistakesHere += 1
            mood = .oops
            line = taps.count < c.rhythm.count
                ? "I counted \(taps.count) taps, but there were \(c.rhythm.count). Listen again!"
                : "That was \(taps.count) taps, a few too many. Listen again!"
            retryRhythm(c)
            return
        }
        let result = RhythmJudge.judge(taps: taps, pattern: c.rhythm, secondsPerBeat: spb)
        if result.grade == .tryAgain {
            run.noteMistake()
            mistakesHere += 1
            mood = .oops
            line = Coach.rhythm(result, n: counter)
            retryRhythm(c)
        } else {
            if result.grade == .great { greatRhythms += 1 }
            succeed(c)
            line = Coach.rhythm(result, n: counter) + (run.combo >= 3 ? " \(run.combo) in a row!" : "")
        }
    }

    private func retryRhythm(_ c: Challenge) {
        taps = []
        ear.expect([])
        flow?.cancel()
        flow = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            await demonstrate(c)
            guard !Task.isCancelled else { return }
            startListening(c)
        }
    }

    /// Improvise: collect what the kid plays; done once they come home.
    /// Play any key: done as soon as one of the allowed keys sounds.
    private func heardNotes() {
        guard phase == .listening, let c = run.current else { return }
        if c.kind == .playAny { heardAnyKey(c); return }
        guard c.kind == .improvise else { return }
        let fresh = ear.recentNotes.filter { $0.onsetTime > improvSince }
        guard let last = fresh.last else { return }
        improvSince = last.onsetTime
        improvNotes += fresh.map(\.midi)
        spark(Set(fresh.map(\.midi)))
        let home = c.answer ?? 60
        if ImprovJudge.isComplete(improvNotes, home: home) {
            let comment = ImprovJudge.comment(improvNotes, home: home, allowed: c.choices)
            succeed(c)
            line = comment
        } else if improvNotes.count >= ImprovJudge.minimumNotes + 4 {
            line = "Love it! Now land on \(letter(home)) to finish."
        }
    }

    private func heardAnyKey(_ c: Challenge) {
        let fresh = ear.recentNotes.filter { $0.onsetTime > improvSince }
        guard let last = fresh.last else { return }
        improvSince = last.onsetTime
        let notes = fresh.map(\.midi)
        if let hit = notes.first(where: { c.choices.isEmpty || c.choices.contains($0) }) {
            improvNotes = [hit]
            spark([hit])
            succeed(c)
            line = Self.anyKeyPraise(hit, counter: counter) + " " + line
        } else {
            improvNotes = [last.midi]
            heardWrong = [last.midi]
            mistakesHere += 1
            mood = .oops
            line = (c.hint ?? "Nearly! Try another key.") + (mistakesHere >= 2 ? " I've lit up some keys for you." : "")
        }
    }

    /// "Low and rumbly!", "That's a black key!", "That's C!"
    private static func anyKeyPraise(_ m: Int, counter: Int) -> String {
        let letter = Piano.name(m).filter { !$0.isNumber && $0 != "-" }.replacingOccurrences(of: "#", with: "♯")
        if Piano.isBlack(m) { return "That's a black key!" }
        if m % 12 == 0 { return m == 60 ? "That's middle C!" : "That's a C!" }
        if m < 48 { return "Low and rumbly!" }
        if m > 72 { return "High and tinkly!" }
        return "You played \(letter)!"
    }

    @State private var didSave = false
    @State private var justDone: Challenge?

    private func finish() {
        ear.expect([])
        line = "You did it!"
        mood = .cheering
        let mine = results.filter { player.owns($0.profileID) }
        let before = mine.reduce(0) { $0 + $1.xp }
        unlockedItems = Wardrobe.newlyUnlocked(from: before, to: before + run.totalXP)
        // Did this lesson finish a unit whose chest is still closed?
        var stars = LessonProgress.byLesson(mine).mapValues(\.bestStars)
        stars[lesson.id] = max(stars[lesson.id] ?? 0, run.stars)
        let opened = Set(mine.map(\.lessonID).filter { $0.hasPrefix("chest-") })
        chestUnit = Treasure.chestsToOpen(starsByLesson: stars, opened: opened).first
        rewards = gameRewards(mine)
        let finishedBefore = Set(mine.filter { $0.stars > 0 }.map(\.lessonID))
        if let story = MusicHistory.story(forLesson: lesson.id), run.stars > 0,
           story.lessonIDs.allSatisfy({ !finishedBefore.contains($0) }) {
            newStory = story
        } else {
            newStory = nil
        }
        save()
        showFinish = true
    }

    /// Level, badges and quests this lesson moved.
    private func gameRewards(_ mine: [LessonResult]) -> GameRewards {
        let before = mine.map(\.record)
        let now = PlayRecord(lessonID: lesson.id, date: Date(), stars: run.stars, accuracy: run.accuracy,
                             xp: run.totalXP, mode: "teach", bestCombo: run.bestCombo, earFirstTry: earFirstTry,
                             greatRhythms: greatRhythms, duets: duets, spotDrills: spotDrills,
                             seconds: Date().timeIntervalSince(startedAt))
        let after = before + [now]
        let streak = Game.longestStreak(logs, owner: player.owns)
        var r = GameRewards()
        r.levelBefore = PlayerLevel(xp: Game.totalXP(before))
        r.levelAfter = PlayerLevel(xp: Game.totalXP(after))
        r.badges = Achievements.newlyEarned(before: AchievementFacts(records: before, streak: streak),
                                            after: AchievementFacts(records: after, streak: max(streak, 1)))
        let (todayBefore, older) = Game.split(before)
        r.questsReady = DailyQuests.quests(on: Date()).filter {
            !$0.isDone(today: todayBefore, everBefore: older) && $0.isDone(today: todayBefore + [now], everBefore: older)
        }
        return r
    }

    private func openChest() {
        guard let unit = chestUnit else { return }
        let mine = results.filter { player.owns($0.profileID) }
        guard !mine.contains(where: { $0.lessonID == Treasure.chestID(unit: unit) }) else { return }
        let before = mine.reduce(0) { $0 + $1.xp }
        modelContext.insert(LessonResult(lessonID: Treasure.chestID(unit: unit), playedAt: Date(), stars: 0,
                                         accuracy: 1, wrongAttempts: 0, seconds: 0,
                                         profileID: player.currentID, mode: "chest", xp: Treasure.chestXP))
        try? modelContext.save()
        unlockedItems += Wardrobe.newlyUnlocked(from: before, to: before + Treasure.chestXP)
            .filter { !unlockedItems.contains($0) }
    }

    private func spark(_ notes: Set<Int>) {
        sparkNotes = notes
        sparkSerial += 1
    }

    private func restart() {
        showFinish = false
        unlockedItems = []
        chestUnit = nil
        run = custom.map { TeacherRun(lesson: lesson, challenges: $0) } ?? TeacherRun(lesson: lesson)
        earFirstTry = 0; greatRhythms = 0; duets = 0; spotDrills = 0; slips = []
        didSave = false
        toldHands = nil
        startedAt = Date()
        begin()
    }

    private func save() {
        guard !didSave else { return }
        didSave = true
        let result = LessonResult(lessonID: lesson.id, playedAt: Date(), stars: run.stars,
                                         accuracy: run.accuracy, wrongAttempts: run.mistakes,
                                         seconds: Date().timeIntervalSince(startedAt),
                                         profileID: player.currentID, mode: "teach", xp: run.totalXP)
        result.bestCombo = run.bestCombo
        result.earFirstTry = earFirstTry
        result.greatRhythms = greatRhythms
        result.duets = duets
        result.spotDrills = spotDrills
        result.slips = FixIt.encode(slips)
        SkillStore.append(skillAttempts, for: player.currentID)
        skillAttempts = []
        modelContext.insert(result)
        try? modelContext.save()
    }
}

/// A little side-to-side shake for a wrong answer.
private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 4), y: 0))
    }
}

/// The end of a lesson with Pip.
private struct TeacherFinishView: View {
    let run: TeacherRun
    /// XP today before this lesson was saved (the query may not have caught up).
    let xpToday: Int
    let hasNext: Bool
    let unlocked: [WardrobeItem]
    let chestUnit: Int?
    let rewards: GameRewards
    let newStory: MusicStory?
    let openChest: () -> Void
    let again: () -> Void
    let next: () -> Void
    let done: () -> Void

    @AppStorage("dailyXPGoal") private var goal = XP.dailyGoal
    @State private var shownXP = 0

    var body: some View {
        ZStack {
            Color.black.opacity(0.2).ignoresSafeArea()
            HStack(spacing: 40) {
                Pip(mood: .cheering, size: 220)
                ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(run.stars == 3 ? "Brilliant!" : "Lesson complete!")
                        .font(.display(54))
                    StarsView(count: run.stars, size: 54, animated: true)
                    HStack(spacing: 18) {
                        stat("\(shownXP)", "XP earned", "bolt.fill", .yellow)
                        stat("\(Int((run.accuracy * 100).rounded()))%", "first try", "target", .green)
                        if run.bestCombo >= 3 {
                            stat("\(run.bestCombo)", "in a row", "flame.fill", .orange)
                        }
                    }
                    GameRewardsStrip(rewards: rewards)
                    if let newStory { NewStoryBanner(story: newStory) }
                    if let chestUnit {
                        TreasureChest(unit: chestUnit, open: openChest)
                    }
                    ForEach(unlocked) { item in
                        NewItemBanner(item: item)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Daily goal").font(.headline)
                        GlassProgress(value: Double(xpToday) / Double(goal), tint: .yellow,
                                      trailing: "\(min(xpToday, goal))/\(goal)")
                    }
                    HStack(spacing: 16) {
                        Button("Again", systemImage: "arrow.counterclockwise", action: again)
                            .glassButton()
                            .voiceButton("Again", action: again)
                        if hasNext {
                            Button("Next lesson", systemImage: "arrow.right", action: next)
                                .glassButton(prominent: true, tint: .green)
                                .voiceButton("Next lesson", action: next)
                        }
                        Button("Back to path", systemImage: "map.fill", action: done)
                            .glassButton(prominent: !hasNext, tint: hasNext ? nil : .green)
                            .voiceButton("Back to path", action: done)
                    }
                    .controlSize(.extraLarge)
                    .font(.title3.bold())
                }
                .padding(.vertical, 4)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .frame(maxWidth: 560)
            }
            .padding(48)
            .glassPanel(cornerRadius: 44)
            ConfettiBurst(trigger: 1)
        }
        .task {
            // Count the XP up.
            let target = run.totalXP
            for v in stride(from: 0, through: target, by: max(1, target / 30)) {
                shownXP = v
                try? await Task.sleep(for: .milliseconds(25))
            }
            shownXP = target
        }
    }

    private func stat(_ value: String, _ label: String, _ symbol: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(value, systemImage: symbol)
                .font(.display(34))
                .foregroundStyle(color)
                .contentTransition(.numericText())
            Text(label).font(.headline).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .glassPanel(cornerRadius: 22)
    }
}
