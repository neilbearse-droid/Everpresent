import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// The very first time at the piano. One instruction at a time, the buddy
/// talking, the keys glowing, and no choices to make: sit down, find middle
/// C, put the hand in C position, walk the fingers, then learn "Mary Had a
/// Little Lamb" in three little bits and play the whole thing. The payoff:
/// the buddy plays their song back with a left hand under it. About five
/// minutes, start to "I'm playing piano".
struct FirstSongView: View {
    @Binding var path: [Route]

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("victoryChimes") private var chimes = true

    enum Stage: Int, CaseIterable {
        case hello, room, sit, middleC, hand, walk, listen, learn, whole, playback, done
    }

    /// CI smoke test: start at a later stage so it can be drawn.
    static var smokeStage: Stage?

    @State private var stage: Stage = .hello
    @State private var line = ""
    @State private var mood: Pip.Mood = .talking
    /// The keys to play in this stage, in order, and how far along we are.
    @State private var target: [Int] = []
    @State private var index = 0
    @State private var phrase = 0
    @State private var green: Set<Int> = []
    @State private var orange: Set<Int> = []
    @State private var misses = 0
    @State private var celebrate = 0
    /// What the buddy is playing (for lighting keys in time).
    @State private var demoNotes: [DemoNote] = []
    @State private var demoDone = false
    @State private var playedAt: [Date] = []
    @State private var shh: Int?
    /// Bumped on every stage change, so stale tasks do nothing.
    @State private var generation = 0

    private let keys = 48...72
    private var name: String { player.name ?? "friend" }
    private var buddy: String { player.buddy.name }
    private var isPlayingStage: Bool { [.middleC, .walk, .learn, .whole].contains(stage) }
    private var current: Int? { isPlayingStage && index < target.count ? target[index] : nil }

    var body: some View {
        VStack(spacing: 18) {
            topBar
            HStack(alignment: .bottom, spacing: 28) {
                VStack(alignment: .leading, spacing: 18) {
                    SpeechBubble(text: line)
                    Pip(mood: mood, size: 180)
                }
                .frame(maxWidth: 520, alignment: .leading)
                centre
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
            actions
                .frame(minHeight: 64)
            keyboard
        }
        .padding(.horizontal, 32).padding(.vertical, 22)
        .screenBackground(player.tint)
        .overlay { ConfettiBurst(trigger: celebrate).ignoresSafeArea() }
        .overlay { if case .needsPermission = ear.status { micPermission } }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            ear.acquire()
            enter(Self.smokeStage ?? .hello)
        }
        .onDisappear {
            generation += 1
            ear.cancelDemo()
            ear.expect([])
            ear.release()
        }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
        .countsAsPractice("firstSong")
    }

    // MARK: - Layout

    private var topBar: some View {
        HStack(spacing: 18) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.title2.bold()).frame(width: 52, height: 52)
                    .glassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            // One segment per step of the journey.
            let steps: [Stage] = [.sit, .middleC, .hand, .walk, .listen, .learn, .whole, .playback]
            HStack(spacing: 6) {
                ForEach(steps, id: \.self) { s in
                    Capsule()
                        .fill(s.rawValue <= stage.rawValue ? AnyShapeStyle(player.tint.gradient) : AnyShapeStyle(Color.primary.opacity(0.12)))
                        .frame(height: 12)
                }
            }
            .animation(.spring, value: stage)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(max(1, steps.firstIndex(of: stage).map { $0 + 1 } ?? 1)) of \(steps.count)")
            EarIndicator()
        }
    }

    @ViewBuilder private var centre: some View {
        switch stage {
        case .hello:
            VStack(spacing: 14) {
                Text("🎹").font(.system(size: 120))
                Text("Your first song").font(.display(54))
                Text("About five minutes. No reading music. Just you, \(buddy) and the piano.")
                    .font(.title3.weight(.semibold)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        case .room:
            VStack(spacing: 16) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.1), lineWidth: 16)
                    Text(shh.map { "\($0)" } ?? "🤫").font(.display(90)).contentTransition(.numericText())
                }
                .frame(width: 220, height: 220)
                Text("Shh…").font(.display(44))
            }
        case .sit:
            VStack(alignment: .leading, spacing: 16) {
                tip("chair.fill", "Front half of the bench")
                tip("arrow.left.and.right", "Facing the middle of the piano")
                tip("shoeprints.fill", "Feet flat on the floor")
                tip("hand.raised.fill", "Shoulders loose, hands relaxed")
            }
            .padding(28)
            .glassPanel(cornerRadius: 30)
        case .middleC:
            VStack(spacing: 12) {
                PianoKeyboardView(range: 57...65, expected: green.isEmpty ? [60] : [], correct: green, wrong: orange, showNames: true)
                    .frame(width: 460, height: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(alignment: .top) {
                        Label("two black keys", systemImage: "arrow.down")
                            .font(.headline.weight(.heavy)).foregroundStyle(.purple)
                            .padding(.horizontal, 12).padding(.vertical, 6).glassCapsule()
                            .offset(x: 18, y: -46)
                    }
                Text("Middle C: just left of the two black keys in the middle")
                    .font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.top, 40)
        case .hand:
            HandDiagram(tint: player.tint).frame(width: 340, height: 330)
        case .walk, .learn, .whole:
            fingerCard
        case .listen, .playback:
            VStack(spacing: 14) {
                Text(stage == .playback ? "🎧 That's YOU playing!" : "🎵 Listen")
                    .font(.display(stage == .playback ? 46 : 54))
                Text(FirstSong.title).font(.title.weight(.bold)).foregroundStyle(.secondary)
                Equalizer(active: ear.isDemonstrating, tint: player.tint).frame(width: 260, height: 90)
            }
        case .done:
            doneCard
        }
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.title2.weight(.bold))
            .labelStyle(TipLabel(tint: player.tint))
    }

    /// The finger to use next, big enough to read from the bench.
    private var fingerCard: some View {
        let finger = current.flatMap { FirstSong.position[$0] }
        return VStack(spacing: 10) {
            if stage == .learn {
                Text(FirstSong.phraseNames[phrase]).font(.title2.weight(.bold)).foregroundStyle(.secondary)
            } else if stage == .whole {
                Text("The whole song").font(.title2.weight(.bold)).foregroundStyle(.secondary)
            }
            ZStack {
                Circle().fill(Color.purple.gradient).frame(width: 190, height: 190)
                    .shadow(color: .purple.opacity(0.4), radius: 18, y: 8)
                Text(finger.map(String.init) ?? "✓").font(.display(120)).foregroundStyle(.white)
                    .contentTransition(.numericText())
            }
            .animation(.spring(duration: 0.3, bounce: 0.4), value: index)
            Text(finger.flatMap { FirstSong.fingerNames[$0] }?.capitalized ?? " ")
                .font(.display(34))
            if let m = current {
                Text("plays \(Piano.name(m).filter(\.isLetter))").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            if stage != .walk, target.count > 1 {
                // Notes of this bit: done ones filled.
                HStack(spacing: 6) {
                    ForEach(0..<target.count, id: \.self) { i in
                        Circle().fill(i < index ? Color.green : Color.primary.opacity(0.15)).frame(width: 12, height: 12)
                    }
                }
                .padding(.top, 6)
            }
        }
    }

    private var doneCard: some View {
        VStack(spacing: 16) {
            Text("You played piano! 🎉").font(.display(52))
            Text(FirstSong.title).font(.title.weight(.bold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(["Found middle C", "Learned C position", "Finger numbers 1 to 5", "Played your first song"], id: \.self) { s in
                    Label(s, systemImage: "checkmark.circle.fill")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.green, .primary)
                }
            }
            .padding(24)
            .glassPanel(cornerRadius: 26, tint: .green.opacity(0.15))
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 18) {
            switch stage {
            case .hello:
                primary("Let's go!") { enter(ear.calibration == nil ? .room : .sit) }
                Button("Already play a bit? Take the skills check") {
                    path.removeLast()
                    path.append(.placement)
                }
                .font(.headline).foregroundStyle(.secondary)
            case .sit:
                primary("I'm sitting!") { enter(.middleC) }
            case .hand:
                primary("My hand is ready") { enter(.walk) }
            case .middleC:
                secondary("Where is it?", "questionmark.circle") {
                    say("Look at the piano picture. Find the pair of black keys nearest the middle of your piano. Middle C is the white key touching them on the left.", .talking)
                }
            case .listen:
                if demoDone {
                    secondary("Hear it again", "arrow.counterclockwise") { listenToSong() }
                    primary("Teach me!") { enter(.learn) }
                }
            case .learn:
                secondary("Hear it again", "speaker.wave.2.fill") { demoPhrase() }
                    .disabled(ear.isDemonstrating)
            case .playback:
                if demoDone {
                    secondary("Hear it again", "arrow.counterclockwise") { playBack() }
                    primary("Ta-da!") { enter(.done) }
                }
            case .done:
                secondary("Play it again", "arrow.counterclockwise") { enter(.whole) }
                primary("Keep going") {
                    path.removeLast()
                    path.append(.path)
                }
            default:
                EmptyView()
            }
        }
    }

    private func primary(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.title.weight(.heavy)).padding(.horizontal, 30).padding(.vertical, 6)
        }
        .glassButton(prominent: true, tint: player.tint)
        .voiceButton(label, action: action)
    }

    private func secondary(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).font(.title3.weight(.bold)).padding(.horizontal, 8)
        }
        .glassButton()
        .voiceButton(label, action: action)
    }

    private var keyboard: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !ear.isDemonstrating)) { context in
            let lit = litByDemo(at: context.date)
            PianoKeyboardView(range: keys,
                              expected: ear.isDemonstrating ? lit : (current.map { [$0] } ?? []),
                              correct: green, wrong: orange, showNames: true,
                              fingers: stage.rawValue >= Stage.hand.rawValue && stage != .done ? FirstSong.position : [:])
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
    }

    private func litByDemo(at date: Date) -> Set<Int> {
        guard let start = ear.demoStartedAt else { return [] }
        let t = date.timeIntervalSince(start)
        return Set(demoNotes.filter { t >= $0.start && t < $0.start + $0.duration }.map(\.midi))
    }

    private var micPermission: some View {
        VStack(spacing: 16) {
            Text("🎤").font(.system(size: 80))
            Text("\(buddy) needs to hear your piano").font(.display(36))
            Text("Turn on the microphone for Piano Teacher in Settings, then come back.")
                .font(.title3).foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .glassButton(prominent: true, tint: player.tint)
        }
        .padding(40)
        .glassPanel(cornerRadius: 34)
        .padding(60)
    }

    // MARK: - Flow

    private func say(_ text: String, _ m: Pip.Mood) {
        withAnimation(.spring(duration: 0.35)) { line = text; mood = m }
    }

    private func enter(_ next: Stage) {
        generation += 1
        let gen = generation
        stage = next
        green = []; orange = []; misses = 0; index = 0
        demoDone = false
        ear.cancelDemo()
        ear.expect([])
        switch next {
        case .hello:
            say("Hi \(name)! I'm \(buddy). In about five minutes you'll play a real song on your piano. Ready?", .talking)
        case .room:
            say("First, shh! Stay quiet for a moment so I can learn what your room sounds like.", .listening)
            Task { await measureRoom(gen) }
        case .sit:
            say("Sit on the front half of the bench, right in the middle of the piano. Get comfy!", .talking)
        case .middleC:
            target = [60]
            say("Find the two black keys together near the middle of the piano. Middle C is the white key just to their LEFT. Press it with any finger!", .listening)
            ear.expect([60])
        case .hand:
            say("Your fingers have numbers! Thumb is 1, pinky is 5. Put your right thumb on middle C, and rest each finger on the next white key.", .talking)
        case .walk:
            target = FirstSong.walk
            say("Let's wake those fingers up. Play each glowing key with the finger it shows: 1, 2, 3, 4, 5.", .listening)
            ear.expect([target[0]])
        case .listen:
            listenToSong()
        case .learn:
            phrase = 0
            startPhrase()
        case .whole:
            target = FirstSong.notes.map(\.midi)
            playedAt = []
            say("Now the whole song, start to finish! Take your time. The keys will show you the way.", .listening)
            ear.expect([target[0]])
        case .playback:
            playBack()
        case .done:
            say("That was amazing, \(name). You found middle C, learned C position, and played a whole song. Come back tomorrow and I'll teach you another one!", .cheering)
            finish()
        }
    }

    private func handle(_ verdict: Verdict?) {
        guard let v = verdict, let want = current, v.expected == [want] else { return }
        if v.isCorrect {
            correct(want)
        } else if !v.wrong.isEmpty {
            wrong(v.wrong)
        }
    }

    private func correct(_ m: Int) {
        green = [m]; orange = []; misses = 0
        if stage == .whole { playedAt.append(Date()) }
        index += 1
        let gen = generation
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            if gen == generation, green == [m] { green = [] }
        }
        if index >= target.count {
            stageComplete()
            return
        }
        ear.expect([target[index]])
        switch stage {
        case .walk:
            switch index {
            case 1: say("Yes! Keep going up, one finger at a time.", .cheering)
            case 4: say("Last one up: finger 5, your pinky.", .listening)
            case 5: say("Pinky on G! Now walk back down to your thumb: 4, 3, 2, 1.", .cheering)
            default: break
            }
        case .learn, .whole:
            let praise = ["Yes!", "Nice!", "That's it!", "Keep going!", "Beautiful!"]
            if index % 3 == 0 { say(praise[(index / 3) % praise.count] + " Follow the glowing key.", .cheering) }
        default:
            break
        }
    }

    private func wrong(_ heard: Set<Int>) {
        guard let want = current else { return }
        misses += 1
        orange = heard
        let gen = generation
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if gen == generation { orange = [] }
        }
        if stage == .middleC {
            if heard.contains(where: { $0 % 12 == 0 }) {
                say("That's a C! But a different one. Middle C is the C nearest the middle of your piano.", .oops)
            } else if misses >= 2 {
                say("Look at the picture: two black keys together, then the white key on their left. That's middle C!", .oops)
            } else {
                say("Close! Find two black keys side by side. Middle C is just to their left.", .oops)
            }
            return
        }
        let finger = FirstSong.position[want] ?? 1
        let fingerName = FirstSong.fingerNames[finger] ?? "finger"
        if heard.allSatisfy({ abs($0 - want) <= 2 }) {
            say("Oops, just next door! Use finger \(finger), your \(fingerName), on the glowing key.", .oops)
        } else {
            say("Not that one. Keep your thumb on middle C and use finger \(finger), your \(fingerName).", .oops)
        }
    }

    private func stageComplete() {
        ear.expect([])
        let gen = generation
        celebrate += 1
        mood = .cheering
        switch stage {
        case .middleC:
            say("YES! That's middle C, your home base. Today's song lives right around it.", .cheering)
            after(2.6, gen) { enter(.hand) }
        case .walk:
            say("Your hand just walked up and back down. That's C position, and it's all you need for your first song!", .cheering)
            after(3.0, gen) { enter(.listen) }
        case .learn:
            if phrase + 1 < FirstSong.phrases.count {
                say(["You nailed bit 1!", "Bit 2, done! You're a natural.", ""][phrase] + " Next bit coming up.", .cheering)
                after(2.4, gen) {
                    phrase += 1
                    startPhrase()
                }
            } else {
                say("All three bits! You know the whole song now. Let's put it together.", .cheering)
                after(2.6, gen) { enter(.whole) }
            }
        case .whole:
            say("YOU JUST PLAYED A WHOLE SONG! 🎉", .cheering)
            after(2.4, gen) { enter(.playback) }
        default:
            break
        }
        chime()
    }

    private func after(_ seconds: Double, _ gen: Int, _ action: @escaping @MainActor () -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if gen == generation { action() }
        }
    }

    private func chime() {
        guard chimes else { return }
        let up = [72, 76, 79, 84]
        let notes = up.enumerated().map { DemoNote(midi: $0.element, start: Double($0.offset) * 0.08, duration: 0.22, step: 0) }
        demoNotes = []
        Task { await ear.demo(notes, then: []) }
    }

    // MARK: Demos

    private func listenToSong() {
        let gen = generation
        demoDone = false
        say("Here's the song. You probably know it! Just listen, and watch the keys.", .dancing)
        let notes = FirstSong.demo(0..<FirstSong.notes.count).map { DemoNote(midi: $0.midi, start: $0.start, duration: $0.duration, step: $0.index) }
        demoNotes = notes
        Task {
            await ear.demo(notes, then: [], listen: true)
            guard gen == generation else { return }
            demoDone = true
            say("That's “\(FirstSong.title)”. Every note is already under your fingers! Let's learn it in three little bits.", .talking)
        }
    }

    private func startPhrase() {
        let range = FirstSong.phrases[phrase]
        target = range.map { FirstSong.notes[$0].midi }
        index = 0
        green = []; orange = []; misses = 0
        demoPhrase()
    }

    private func demoPhrase() {
        let gen = generation
        let range = FirstSong.phrases[phrase]
        say(phrase == 0 ? "Bit 1. Listen first…" : "Bit \(phrase + 1). Listen…", .dancing)
        let notes = FirstSong.demo(range).map { DemoNote(midi: $0.midi, start: $0.start, duration: $0.duration, step: $0.index) }
        demoNotes = notes
        let next: Set<Int> = index < target.count ? [target[index]] : []
        Task {
            await ear.demo(notes, then: next, listen: true)
            guard gen == generation else { return }
            say("Your turn! Play the glowing keys. Watch the big number for which finger.", .listening)
        }
    }

    private func playBack() {
        let gen = generation
        demoDone = false
        say("Now listen. This is YOUR song, and I'm adding a left hand underneath…", .dancing)
        let gaps = zip(playedAt, playedAt.dropFirst()).map { $1.timeIntervalSince($0) }
        let b = FirstSong.beatSeconds(fromGaps: gaps)
        let notes = FirstSong.playback(beatSeconds: b).map { DemoNote(midi: $0.midi, start: $0.start, duration: $0.duration, step: max(0, $0.index)) }
        demoNotes = notes
        Task {
            // A breath before the music starts.
            try? await Task.sleep(for: .milliseconds(600))
            guard gen == generation else { return }
            await ear.demo(notes, then: [])
            guard gen == generation else { return }
            demoDone = true
            celebrate += 1
            say("That's you, \(name). You're playing the piano. 🎹", .cheering)
        }
    }

    // MARK: Room and saving

    /// Two seconds of quiet to learn the room's noise, so the ear hears this
    /// piano properly from the very first note. If there's no microphone,
    /// carry on: the ear has a sensible automatic floor.
    private func measureRoom(_ gen: Int) async {
        try? await Task.sleep(for: .seconds(1.2))
        guard gen == generation else { return }
        for n in [2, 1] {
            shh = n
            if n == 2 {
                Task {
                    let samples = await ear.record(seconds: 2.0)
                    await saveRoom(samples, gen)
                }
            }
            try? await Task.sleep(for: .seconds(1))
            guard gen == generation else { return }
        }
    }

    private func saveRoom(_ samples: [Float], _ gen: Int) async {
        let rate = ear.sampleRate
        let config = ear.config
        let frames = await Task.detached {
            SpectralAnalyzer(sampleRate: rate, config: config, tuning: .standard).process(samples).filter(\.isWarm)
        }.value
        if let floor = NoiseFloor.measure(from: frames, percentile: config.floorPercentile, marginDB: config.floorMarginDB) {
            let calibration = Calibration(noiseFloor: floor, tuning: ear.calibration?.tuning ?? .standard)
            modelContext.insert(PianoSetup(calibration: calibration))
            try? modelContext.save()
            ear.apply(calibration)
        }
        shh = nil
        guard gen == generation else { return }
        say("Got it, thanks!", .cheering)
        after(1.0, gen) { enter(.sit) }
    }

    private func finish() {
        FirstSong.markDone(for: player.currentID)
        if player.placement == nil, let first = Course.units.first?.lessonIDs.first {
            // Start the path at the beginning: nothing is skipped.
            player.setPlacement(Placement.Result(startLessonID: first, passed: 0, date: Date()), for: player.currentID)
        }
    }
}

// MARK: - Pieces

private struct TipLabel: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.icon
                .font(.title.weight(.bold))
                .foregroundStyle(tint)
                .frame(width: 52)
            configuration.title
        }
    }
}

/// A right hand seen from above, fingers numbered 1 (thumb) to 5 (pinky).
private struct HandDiagram: View {
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            // Finger lengths and x positions, thumb first.
            let fingers: [(x: CGFloat, len: CGFloat)] = [(0.13, 0.30), (0.33, 0.50), (0.50, 0.56), (0.67, 0.52), (0.84, 0.40)]
            ZStack {
                RoundedRectangle(cornerRadius: w * 0.12)
                    .fill(tint.opacity(0.35))
                    .frame(width: w * 0.72, height: h * 0.42)
                    .position(x: w * 0.55, y: h * 0.76)
                ForEach(0..<5, id: \.self) { i in
                    let f = fingers[i]
                    let top = h * (0.58 - f.len)
                    Capsule()
                        .fill(tint.opacity(0.35))
                        .frame(width: w * 0.14, height: h * f.len + h * 0.14)
                        .rotationEffect(.degrees(i == 0 ? -28 : 0), anchor: .bottom)
                        .position(x: w * f.x, y: top + (h * f.len + h * 0.14) / 2)
                    Text("\(i + 1)")
                        .font(.system(size: w * 0.08, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: w * 0.12, height: w * 0.12)
                        .background(Circle().fill(Color.purple))
                        .position(x: w * f.x + (i == 0 ? -w * 0.07 : 0), y: top + w * 0.08 + (i == 0 ? h * 0.06 : 0))
                }
                Text("Right hand").font(.headline.weight(.heavy)).foregroundStyle(.secondary)
                    .position(x: w * 0.55, y: h * 0.78)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("A right hand. Thumb is finger 1, pointer 2, middle 3, ring 4, pinky 5.")
    }
}

/// Bars that bounce while music plays.
private struct Equalizer: View {
    let active: Bool
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<9, id: \.self) { i in
                    let v = active ? 0.25 + 0.75 * abs(sin(t * (2.1 + Double(i) * 0.37) + Double(i))) : 0.15
                    Capsule().fill(tint.gradient).frame(height: CGFloat(90 * v))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
