import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// Loud & Soft: playing with dynamics. The kid first shows their own soft
/// and loud on this piano; every note after that is judged against those.
/// The pets react: Clyde covers his ears at a big forte, Pip leans in to
/// hear a whisper.
struct DynamicsView: View {
    @Binding var path: [Route]
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query private var results: [LessonResult]

    @State private var current: Dynamics.Challenge?
    @State private var index = 0
    @State private var levels: [Float] = []
    @State private var judgement: Dynamics.Judgement?
    @State private var range: Dynamics.Range?
    @State private var line = ""
    @State private var lastPosition: Double?
    @State private var reaction: Pip.Mood = .idle
    @State private var startedAt = Date()
    @State private var rangeProblem = false

    private var rangeKey: String { "dynamicsRange.\(player.currentID?.uuidString ?? "guest")" }

    private func best(_ id: String) -> Int {
        results.filter { player.owns($0.profileID) && $0.mode == "dynamics" && $0.lessonID == id }.map(\.stars).max() ?? 0
    }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            list.frame(width: 340)
            if let current { stage(current) } else { welcome }
        }
        .padding(24)
        .screenBackground(player.tint)
        .navigationTitle("Loud & Soft")
        .onAppear {
            ear.acquire()
            if let data = UserDefaults.standard.data(forKey: rangeKey) { range = try? JSONDecoder().decode(Dynamics.Range.self, from: data) }
        }
        .onDisappear { ear.expect([]); ear.release() }
        .onChange(of: ear.loudnessSerial) { heard(ear.lastLoudness) }
        .onChange(of: ear.verdictSerial) {
            guard let v = ear.lastVerdict, !v.isCorrect, let t = target else { return }
            line = "That was \(v.wrong.sorted().map { Self.noteName($0) }.first ?? "another note"). Play \(t.notes.map { Self.noteName($0) }.joined(separator: " + "))."
        }
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Loud & Soft").font(.display(34))
                Text("Music isn't just the right notes. It's how you play them.").font(.subheadline).foregroundStyle(.secondary)
                ForEach(Dynamics.challenges) { c in
                    let locked = c.kind != .findRange && range == nil
                    Button { begin(c) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: locked ? "lock.fill" : c.symbol).font(.title2).frame(width: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).font(.headline)
                                if c.kind == .findRange, let range {
                                    Text("Soft \(Int(range.soft)) · loud \(Int(range.loud))").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            StarsView(count: best(c.id), size: 16)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .glassPanel(cornerRadius: 20, tint: current?.id == c.id ? player.tint.opacity(0.35) : nil)
                    }
                    .buttonStyle(.plain)
                    .disabled(locked)
                    .opacity(locked ? 0.5 : 1)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            HStack(alignment: .bottom, spacing: 30) {
                // The player's own teacher in the middle, the other two either side.
                let others = Buddy.allCases.filter { $0 != player.buddy }
                Pip(mood: .listening, size: 120, outfit: PipOutfit(), buddy: others[0])
                Pip(mood: .talking, size: 150)
                Pip(mood: .oops, size: 120, outfit: PipOutfit(), buddy: others[1])
            }
            SpeechBubble(text: range == nil
                         ? "First, show me your softest whisper and your biggest giant. Tap \u{201C}Find your soft and loud\u{201D}."
                         : "Pick a challenge. Watch the meter: whisper on the left, giant on the right!")
                .font(.title3)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Playing

    private var target: Dynamics.Target? {
        guard let current, judgement == nil, current.targets.indices.contains(index) else { return nil }
        return current.targets[index]
    }

    private func stage(_ c: Dynamics.Challenge) -> some View {
        let lesson = Dynamics.lesson(c)
        let states = Dictionary(uniqueKeysWithValues: lesson.events.indices.filter { !lesson.events[$0].isRest }.enumerated().map { (k, i) in
            (i, k < index ? EventState.done : k == index && judgement == nil ? EventState.current : EventState.upcoming)
        })
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 18) {
                Pip(mood: judgement.map { $0.stars >= 2 ? .cheering : .oops } ?? (reaction == .idle ? .talking : reaction), size: 110)
                SpeechBubble(text: judgement?.line ?? (line.isEmpty ? c.tip : line)).font(.title3)
                Spacer(minLength: 0)
            }
            ScoreView(layout: ScoreLayout(lesson: lesson), states: states, focusEvent: states.first { $0.value == .current }?.key)
                .scorePaper()
                .frame(height: 250)
            meter
            if let j = judgement {
                finish(c, j)
            } else if let t = target {
                HStack(spacing: 12) {
                    if let level = t.level {
                        Label("Play \(t.notes.map { Self.noteName($0) }.joined(separator: " + ")) · \(level.name)",
                              systemImage: level.isSoft ? "speaker.wave.1" : "speaker.wave.3.fill")
                    } else {
                        Label("Play \(t.notes.map { Self.noteName($0) }.joined(separator: " + ")) · \(c.kind == .crescendo ? "a bit louder each time" : "a bit softer each time")",
                              systemImage: c.kind == .crescendo ? "arrow.up.right" : "arrow.down.right")
                    }
                    Spacer()
                    Button("Start again", systemImage: "arrow.counterclockwise") { begin(c) }.glassButton()
                }
                .font(.title3.bold())
            }
            if let story = c.story {
                Label(story, systemImage: "book.closed.fill").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Where the last note landed, from whisper to giant.
    private var meter: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(LinearGradient(colors: [.mint.opacity(0.5), .yellow.opacity(0.5), .orange.opacity(0.7), .red.opacity(0.8)],
                                                  startPoint: .leading, endPoint: .trailing))
                    Rectangle().fill(.white.opacity(0.8)).frame(width: 2).offset(x: geo.size.width / 2)
                    if let p = lastPosition {
                        Circle().fill(.white).frame(width: 30, height: 30)
                            .shadow(radius: 4)
                            .overlay(Circle().stroke(player.tint, lineWidth: 4))
                            .offset(x: CGFloat(p) * (geo.size.width - 30))
                            .animation(.spring(duration: 0.4, bounce: 0.4), value: p)
                    }
                }
            }
            .frame(height: 30)
            HStack {
                Label("whisper", systemImage: "speaker.wave.1").font(.caption.bold())
                Spacer()
                Label("giant", systemImage: "speaker.wave.3.fill").font(.caption.bold())
            }
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .glassPanel(cornerRadius: 20)
    }

    private func finish(_ c: Dynamics.Challenge, _ j: Dynamics.Judgement) -> some View {
        HStack(spacing: 16) {
            StarsView(count: j.stars, size: 40, animated: true)
            if rangeProblem {
                Text("I couldn't hear much difference. Make the soft ones barely a touch, and the loud ones big!").font(.headline)
            }
            Spacer()
            Button("Again", systemImage: "arrow.counterclockwise") { begin(c) }.glassButton()
                .voiceButton("Again") { begin(c) }
            if let next = Dynamics.challenges.drop(while: { $0.id != c.id }).dropFirst().first, range != nil {
                Button("Next challenge", systemImage: "arrow.right") { begin(next) }
                    .glassButton(prominent: true, tint: player.tint)
                    .voiceButton("Next challenge") { begin(next) }
            }
        }
        .font(.title3.bold())
        .overlay { ConfettiBurst(trigger: j.stars == 3 ? 1 : 0).allowsHitTesting(false) }
    }

    private func begin(_ c: Dynamics.Challenge) {
        current = c
        index = 0
        levels = []
        judgement = nil
        line = ""
        lastPosition = nil
        reaction = .idle
        rangeProblem = false
        startedAt = Date()
        ear.expect(Set(c.targets[0].notes))
    }

    private func heard(_ reading: PeakMeter.Reading?) {
        guard let reading, let c = current, let t = target, Set(t.notes).isSubset(of: reading.keys) else { return }
        let db = reading.peakDB
        levels.append(db)
        // Feedback on this note.
        let r = range ?? Dynamics.Range(soft: db - 6, loud: db + 6)
        lastPosition = range == nil ? nil : r.position(db)
        if let level = t.level, range != nil, c.kind == .markings {
            let ok = r.matches(db, level)
            line = ok ? (level.isSoft ? "Lovely and soft." : "Big and bold!") : (level.isSoft ? "Softer! Barely touch it." : "Louder! Use your arm.")
        } else if c.kind == .findRange {
            line = index < 2 ? "Softer still… like a secret." : index == 2 ? "Now LOUD, like a giant stomping!" : "Bigger!"
        }
        let position = lastPosition ?? 0.5
        reaction = position > 0.85 ? .oops : position < 0.2 ? .listening : .dancing
        index += 1
        if index < c.targets.count {
            ear.expect(Set(c.targets[index].notes))
        } else {
            ear.expect([])
            complete(c)
        }
    }

    private func complete(_ c: Dynamics.Challenge) {
        var j: Dynamics.Judgement
        if c.kind == .findRange {
            let found = Dynamics.range(soft: Array(levels.prefix(3)), loud: Array(levels.suffix(3)))
            if let found, found.isUsable {
                range = found
                if let data = try? JSONEncoder().encode(found) { UserDefaults.standard.set(data, forKey: rangeKey) }
                j = Dynamics.Judgement(right: [], stars: 3, accuracy: 1,
                                       line: "Got it! Your whisper and your giant are \(Int(found.spread)) steps apart. Now try the challenges.")
            } else {
                rangeProblem = true
                j = Dynamics.Judgement(right: [], stars: 0, accuracy: 0, line: "Let's try that again, with more difference.")
            }
        } else {
            j = Dynamics.judge(c, levels: levels, range: range ?? Dynamics.Range(soft: 30, loud: 50))
        }
        judgement = j
        let r = LessonResult(lessonID: c.id, playedAt: Date(), stars: j.stars, accuracy: j.accuracy, wrongAttempts: 0,
                             seconds: Date().timeIntervalSince(startedAt), profileID: player.currentID, mode: "dynamics", xp: 5 + 5 * j.stars)
        modelContext.insert(r)
        try? modelContext.save()
    }

    static func noteName(_ m: Int) -> String {
        ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"][((m % 12) + 12) % 12]
    }
}
