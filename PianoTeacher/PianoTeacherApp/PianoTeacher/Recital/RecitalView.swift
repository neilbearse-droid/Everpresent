import PianoLessons
import SwiftData
import SwiftUI

/// Recital Prep: pick the piece and the date, then a countdown, today's
/// rehearsal, the road to the recital, and the buddy cheering you on.
struct RecitalView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query private var results: [LessonResult]
    @State private var plan: RecitalPlan?
    @State private var loaded = false
    @State private var editing = false
    @State private var cheer = 0

    var body: some View {
        Group {
            if let plan, !editing {
                planView(plan)
            } else {
                RecitalSetup(path: $path, existing: plan) { new in
                    RecitalStore.save(new, for: player.currentID)
                    withAnimation(.snappy) { plan = new; editing = false }
                    cheer += 1
                } cancel: {
                    if plan != nil { editing = false } else { path.removeLast() }
                }
            }
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Recital Prep")
        .overlay { ConfettiBurst(trigger: cheer).allowsHitTesting(false) }
        .onAppear {
            if !loaded { plan = RecitalStore.load(player.currentID); loaded = true }
        }
    }

    // MARK: The plan

    private var records: [PlayRecord] { results.filter { player.owns($0.profileID) }.map(\.record) }

    @ViewBuilder
    private func planView(_ plan: RecitalPlan) -> some View {
        let now = Date()
        let records = records
        if let piece = LessonLibrary.lesson(plan.pieceID),
           let progress = Recital.progress(plan, records: records) {
            let left = Recital.daysLeft(plan, now: now)
            HStack(alignment: .top, spacing: 28) {
                VStack(spacing: 18) {
                    CountdownCard(plan: plan, daysLeft: left, fraction: progress.fraction, tint: player.tint)
                    Pip(mood: left <= 0 ? .cheering : .talking, size: 130)
                    SpeechBubble(text: Recital.pepTalk(plan, progress: progress, now: now)).font(.title3)
                    Spacer(minLength: 0)
                }
                .frame(width: 380)

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if left < 0 {
                            ReflectionCard(plan: plan) { reflection in
                                var p = plan
                                p.reflection = reflection.rawValue
                                RecitalStore.save(p, for: player.currentID)
                                self.plan = p
                                cheer += 1
                            } another: {
                                RecitalStore.save(nil, for: player.currentID)
                                self.plan = nil
                            }
                        } else {
                            todayCard(plan, records: records, now: now)
                        }
                        roadCard(plan, progress: progress, now: now)
                        pieceCard(plan, piece: piece, progress: progress)
                        HStack(spacing: 14) {
                            Button("Change piece or date", systemImage: "calendar") { editing = true }.glassButton()
                            Button("Family Concert", systemImage: "music.mic") { path.append(.concert) }.glassButton()
                            Button("Cancel recital", systemImage: "xmark", role: .destructive) {
                                RecitalStore.save(nil, for: player.currentID)
                                withAnimation { self.plan = nil }
                            }
                            .glassButton()
                        }
                        .font(.headline)
                    }
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
            }
        } else {
            ContentUnavailableView {
                Label("That piece is missing", systemImage: "questionmark.folder")
            } description: {
                Text("It may have been deleted from My Pieces.")
            } actions: {
                Button("Pick another piece") { editing = true }.glassButton(prominent: true)
            }
        }
    }

    private func todayCard(_ plan: RecitalPlan, records: [PlayRecord], now: Date) -> some View {
        let tasks = Recital.today(plan, records: records, now: now)
        let done = tasks.filter(\.done).count
        let next = tasks.firstIndex { !$0.done }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today's rehearsal").font(.display(34))
                Spacer()
                Text(done == tasks.count ? "All done! 🎉" : "\(done) of \(tasks.count) done")
                    .font(.headline).foregroundStyle(.secondary)
            }
            ForEach(Array(tasks.enumerated()), id: \.element.id) { i, task in
                RehearsalRow(task: task, isNext: next == i) { path.append(task.action.route) }
            }
        }
        .padding(24)
        .glassPanel(cornerRadius: 32)
    }

    private func roadCard(_ plan: RecitalPlan, progress: Recital.Progress, now: Date) -> some View {
        let milestones = Recital.milestones(plan, progress: progress)
        let target = Recital.targetPhase(plan, now: now)
        let behind = progress.phase < target && target <= .perform && !progress.ready
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Road to the recital").font(.display(28))
                Spacer()
                Label(progress.ready ? "Ready!" : (behind ? "A little behind" : "On track"),
                      systemImage: progress.ready ? "star.fill" : (behind ? "tortoise.fill" : "checkmark.circle.fill"))
                    .font(.headline)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .glassCapsule(tint: progress.ready ? .yellow : (behind ? .orange : .green))
            }
            ForEach(milestones) { m in
                HStack(spacing: 12) {
                    Image(systemName: m.met ? "checkmark.circle.fill" : m.phase.symbol)
                        .font(.title3)
                        .foregroundStyle(m.met ? .green : (m.phase == progress.phase ? player.tint : .secondary))
                        .frame(width: 30)
                    Text(m.title).font(.title3.weight(m.phase == progress.phase ? .bold : .regular))
                    Spacer()
                    Text(m.due, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .opacity(m.met ? 0.7 : 1)
            }
            HStack(spacing: 12) {
                Image(systemName: "star.fill").font(.title3).foregroundStyle(.yellow).frame(width: 30)
                Text(plan.event).font(.title3.bold())
                Spacer()
                Text(plan.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    .font(.subheadline.monospacedDigit().bold())
            }
        }
        .padding(24)
        .glassPanel(cornerRadius: 32)
    }

    private func pieceCard(_ plan: RecitalPlan, piece: Lesson, progress: Recital.Progress) -> some View {
        let sections = Recital.sections(of: piece)
        return VStack(alignment: .leading, spacing: 12) {
            Text(piece.title).font(.display(28))
            Text("\(sections.count) sections · \(piece.barCount) bars · \(piece.hands == .both ? "both hands" : "\(piece.hands.rawValue) hand")")
                .font(.headline).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(sections) { s in
                        let tricky = s.index == progress.trickySection && progress.phase > .learn
                        Button {
                            path.append(.learn(Recital.sectionID(plan.pieceID, s, hand: .both)))
                        } label: {
                            VStack(spacing: 2) {
                                Text(tricky ? "\(s.name) 🔥" : s.name).font(.headline)
                                Text(s.bars).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 6)
                        }
                        .glassButton(tint: tricky ? .orange : nil)
                    }
                }
            }
            .scrollIndicators(.hidden)
            HStack(spacing: 12) {
                Button("Learn the whole piece", systemImage: "book.fill") { path.append(.learn(plan.pieceID)) }
                    .glassButton()
                Button("Play it at 75%", systemImage: "metronome.fill") { path.append(.play(plan.pieceID, 75)) }
                    .glassButton()
                Button("Mock recital", systemImage: "music.mic") { path.append(.perform(plan.pieceID, 100)) }
                    .glassButton(prominent: true, tint: player.tint)
            }
            .font(.headline)
            Text("🔥 marks your trickiest section. Tap any section to practise just that bit.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(24)
        .glassPanel(cornerRadius: 32)
    }
}

extension Recital.Task {
    /// For voice and accessibility.
    var startLabel: String { done ? "Again" : "Start" }
}

/// The big countdown.
private struct CountdownCard: View {
    let plan: RecitalPlan
    let daysLeft: Int
    let fraction: Double
    let tint: Color

    var body: some View {
        VStack(spacing: 10) {
            Text(plan.event.uppercased()).font(.caption.weight(.heavy)).foregroundStyle(.secondary)
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 14)
                Circle().trim(from: 0, to: fraction)
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(duration: 0.8), value: fraction)
                VStack(spacing: 0) {
                    switch daysLeft {
                    case ..<0:
                        Text("🎉").font(.system(size: 64))
                        Text("YOU DID IT").font(.headline.weight(.heavy))
                    case 0:
                        Text("TODAY").font(.display(40))
                        Text("YOU'RE ON! ⭐️").font(.headline.weight(.heavy))
                    case 1:
                        Text("1").font(.display(72)).contentTransition(.numericText())
                        Text("DAY TO GO").font(.headline.weight(.heavy))
                    default:
                        Text("\(daysLeft)").font(.display(72)).contentTransition(.numericText())
                        Text("DAYS TO GO").font(.headline.weight(.heavy))
                    }
                }
            }
            .frame(width: 200, height: 200)
            Text(plan.date, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.headline)
            Text("\(Int((fraction * 100).rounded()))% ready").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .glassPanel(cornerRadius: 32, tint: tint)
    }
}

/// One rehearsal job for today.
private struct RehearsalRow: View {
    let task: Recital.Task
    let isNext: Bool
    let start: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().fill(task.done ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.primary.opacity(0.08)))
                Image(systemName: task.done ? "checkmark" : task.symbol)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(task.done ? .white : .primary)
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(.title3.bold()).strikethrough(task.done, color: .secondary)
                Text(task.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text("\(task.minutes) min").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            Button(action: start) {
                Label(task.startLabel, systemImage: task.done ? "arrow.counterclockwise" : "play.fill")
                    .frame(minWidth: 100)
            }
            .glassButton(prominent: isNext, tint: isNext ? .green : nil)
            .font(.headline)
            .modifier(StartVoice(enabled: isNext, action: start))
        }
        .padding(.vertical, 4)
        .opacity(task.done ? 0.75 : 1)
    }
}

private struct StartVoice: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if enabled { content.voiceButton("Start", action: action) } else { content }
    }
}

/// After the recital: how did it go?
private struct ReflectionCard: View {
    let plan: RecitalPlan
    let answer: (Recital.Reflection) -> Void
    let another: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How did \(plan.event.lowercased()) go?").font(.display(32))
            if let r = plan.reflection.flatMap(Recital.Reflection.init(rawValue:)) {
                SpeechBubble(text: r.reply).font(.title3)
                Button("Plan another recital", systemImage: "calendar.badge.plus", action: another)
                    .glassButton(prominent: true, tint: .green)
                    .font(.headline)
            } else {
                ForEach(Recital.Reflection.allCases, id: \.self) { r in
                    Button { answer(r) } label: {
                        Text(r.title).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .glassButton()
                }
            }
        }
        .padding(24)
        .glassPanel(cornerRadius: 32, tint: .yellow)
    }
}

/// Choosing the piece, the event and the date.
struct RecitalSetup: View {
    @Binding var path: [Route]
    let existing: RecitalPlan?
    let create: (RecitalPlan) -> Void
    let cancel: () -> Void
    @Environment(PlayerState.self) private var player
    @State private var pieceID: String?
    @State private var event = "Recital"
    @State private var date = Calendar.current.date(byAdding: .day, value: 21, to: Date())!
    @State private var mine: [Lesson] = []

    private var songs: [Lesson] { LessonLibrary.all.filter { $0.lessonKind == .song } }

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 18) {
                Pip(mood: .talking, size: 140)
                SpeechBubble(text: "Got a recital coming up? Pick your piece and the date, and I'll make a plan to get you ready. You're going to be great!")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 14) {
                    TextField("What's it called?", text: $event)
                        .font(.title3.bold())
                        .textFieldStyle(.roundedBorder)
                    DatePicker("Recital day", selection: $date,
                               in: Calendar.current.date(byAdding: .day, value: 1, to: Date())!...Calendar.current.date(byAdding: .year, value: 1, to: Date())!,
                               displayedComponents: .date)
                        .font(.headline)
                    let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                               to: Calendar.current.startOfDay(for: date)).day ?? 0
                    Text(days < 7 ? "Only \(days) day\(days == 1 ? "" : "s")! I'll squeeze the plan, so pick a piece you already know."
                         : "\(days) days. That's plenty if you practise most days.")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("Cancel", action: cancel).glassButton()
                        Spacer()
                        Button {
                            guard let pieceID else { return }
                            create(RecitalPlan(pieceID: pieceID, event: event.isEmpty ? "Recital" : event,
                                               date: date, started: existing?.pieceID == pieceID ? existing!.started : Date()))
                        } label: {
                            Label("Make my plan", systemImage: "sparkles").font(.title3.bold())
                        }
                        .glassButton(prominent: true, tint: player.tint)
                        .disabled(pieceID == nil)
                        .voiceButton("Make my plan", enabled: pieceID != nil) {
                            if let pieceID {
                                create(RecitalPlan(pieceID: pieceID, event: event.isEmpty ? "Recital" : event, date: date, started: Date()))
                            }
                        }
                    }
                }
                .padding(20)
                .glassPanel(cornerRadius: 28)
                Spacer(minLength: 0)
            }
            .frame(width: 400)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Your piece").font(.display(34))
                        Spacer()
                        Button("Import from your teacher", systemImage: "doc.badge.plus") { path.append(.myPieces) }
                            .glassButton()
                            .font(.headline)
                    }
                    if !mine.isEmpty {
                        Text("MY PIECES").font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                        pieceGrid(mine)
                    }
                    Text("FROM THE COURSE").font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                    pieceGrid(songs)
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .onAppear {
            mine = MyPieces.shared.all
            if let existing {
                // A deleted piece mustn't come back pre-selected.
                if LessonLibrary.lesson(existing.pieceID) != nil { pieceID = existing.pieceID }
                event = existing.event; date = existing.date
            }
        }
    }

    private func pieceGrid(_ lessons: [Lesson]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
            ForEach(lessons) { l in
                let picked = pieceID == l.id
                Button {
                    withAnimation(.snappy) { pieceID = l.id }
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l.title)
                                .font(.headline)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(l.barCount) bars · \(l.hands == .both ? "both hands" : "\(l.hands.rawValue) hand")")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(picked ? Color.green : Color.secondary.opacity(0.4))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
                    .contentShape(.rect(cornerRadius: 20))
                    .glassPanel(cornerRadius: 20, tint: picked ? player.tint : nil, interactive: true)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20)
                            .strokeBorder(picked ? player.tint : .clear, lineWidth: 2.5)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
    }
}
