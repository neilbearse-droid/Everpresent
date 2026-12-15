import PianoLessons
import SwiftData
import SwiftUI

/// Everything the studio needs to know right now, for one player. Built
/// from their results (see `Studio` in PianoLessons for the rules).
struct StudioSnapshot {
    let records: [PlayRecord]
    let level: ExamLevel
    let week: Int
    let homework: Studio.Homework
    let plan: [Studio.PracticeItem]
    let readiness: Studio.Readiness

    var doneToday: Int { plan.filter(\.done).count }
    var minutesLeft: Int { plan.filter { !$0.done }.map(\.minutes).reduce(0, +) }

    /// When this player started with their teacher (week 1, day 1).
    static func startDate(for profileID: UUID?) -> Date {
        let key = "studioStart-\(profileID?.uuidString ?? "none")"
        if let t = UserDefaults.standard.object(forKey: key) as? Double { return Date(timeIntervalSince1970: t) }
        let start = Calendar.current.startOfDay(for: Date())
        UserDefaults.standard.set(start.timeIntervalSince1970, forKey: key)
        return start
    }

    static func make(results: [LessonResult], profileID: UUID?, owns: (UUID?) -> Bool,
                     favouriteSong: String?, now: Date = Date()) -> StudioSnapshot {
        let cal = Calendar.current
        let records = results.filter { owns($0.profileID) }.map(\.record)
        let start = startDate(for: profileID)
        let days = max(0, cal.dateComponents([.day], from: start, to: cal.startOfDay(for: now)).day ?? 0)
        let week = days / 7
        let weekStart = cal.date(byAdding: .day, value: week * 7, to: start) ?? start
        let homework = Studio.homework(records: records, week: week, weekStart: weekStart, calendar: cal)
        let plan = Studio.dailyPlan(records: records, homework: homework, favouriteSong: favouriteSong, now: now, calendar: cal)
        let level = Studio.currentLevel(records)
        return StudioSnapshot(records: records, level: level, week: week, homework: homework, plan: plan,
                              readiness: Studio.readiness(level, records: records, calendar: cal))
    }
}

extension Studio.PracticeItem.Action {
    var route: Route {
        switch self {
        case .teach(let id): .teach(id)
        case .learn(let id): .learn(id)
        case .play(let id, let tempo): .play(id, tempo)
        case .drill(let id): .drill(id)
        case .perform(let id, let tempo): .perform(id, tempo)
        case .breathe: .breathe
        case .fixIt(let id): .fixIt(id)
        case .songBook: .songBook
        case .arcade: .arcade
        }
    }
}

/// The teacher's studio: the buddy's note, today's practice plan, this
/// week's homework, progress toward the next exam, and the mock exam.
struct StudioView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query private var results: [LessonResult]
    @Query(sort: \SongChart.createdAt, order: .reverse) private var charts: [SongChart]
    @State private var examStart: Date?
    @State private var coachFocus: SkillState?
    @State private var coachDrill = ""
    @State private var examResult: MockExam.Result?
    @State private var showLevel = false

    private var favourite: String? {
        charts.first { $0.profileID == player.currentID || $0.profileID == nil }?.title
    }

    var body: some View {
        let snap = StudioSnapshot.make(results: results, profileID: player.currentID, owns: player.owns,
                                       favouriteSong: favourite)
        HStack(alignment: .top, spacing: 28) {
            teacherColumn(snap)
                .frame(width: 380)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if let examStart {
                        examCard(snap, since: examStart)
                    }
                    if let recital = RecitalStore.load(player.currentID), Recital.daysLeft(recital, now: Date()) >= 0 {
                        recitalBanner(recital, records: snap.records)
                    }
                    if let coachFocus {
                        CoachFocusCard(state: coachFocus, lessonID: coachDrill, path: $path)
                    }
                    todayCard(snap)
                    homeworkCard(snap)
                    exploreRow
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("\(player.buddy.name)'s Studio")
        .onAppear {
            let drill = SkillStore.todaysDrill(player.currentID)
            coachFocus = drill?.state
            coachDrill = drill?.lessonID ?? ""
            examStart = Self.loadExamStart(player.currentID, snap.level)
            checkExam(snap)
        }
        .onChange(of: results.count) { checkExam(snap) }
        .overlay {
            if let examResult {
                ExamResultView(level: snap.level, result: examResult) { self.examResult = nil }
            }
        }
    }

    // MARK: The teacher

    private func teacherColumn(_ snap: StudioSnapshot) -> some View {
        let note = Studio.teacherNote(buddy: player.buddy, name: player.name, records: snap.records,
                                      homework: snap.homework, plan: snap.plan, now: Date())
        let allDone = snap.doneToday == snap.plan.count
        return VStack(spacing: 18) {
            Pip(mood: allDone ? .cheering : .talking, size: 150)
            SpeechBubble(text: note)
                .font(.title3)
            levelCard(snap)
            Spacer(minLength: 0)
        }
    }

    private func levelCard(_ snap: StudioSnapshot) -> some View {
        let r = snap.readiness
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("WORKING TOWARD").font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                    Text(snap.level.name).font(.display(30))
                }
                Spacer()
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.1), lineWidth: 9)
                    Circle().trim(from: 0, to: r.fraction)
                        .stroke(player.tint.gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int((r.fraction * 100).rounded()))%").font(.headline.monospacedDigit())
                }
                .frame(width: 66, height: 66)
            }
            requirement("Lessons", r.lessonsDone, r.lessonsTotal, "book.fill")
            requirement("Pieces polished", r.piecesPolished, r.piecesNeeded, "music.note")
            requirement("Technique at speed", r.techniquePassed, r.techniqueTotal, "hand.raised.fingers.spread.fill")
            requirement("Ear tests", min(r.goodEarDrills, Studio.Readiness.drillsNeeded), Studio.Readiness.drillsNeeded, "ear.fill")
            requirement("Sight reading", min(r.goodSightReads, Studio.Readiness.drillsNeeded), Studio.Readiness.drillsNeeded, "eye.fill")
            Text("Most students take \(snap.level.typicalMonths.lowerBound)–\(snap.level.typicalMonths.upperBound) months per level, practising most days. Slow and steady is how it's done.")
                .font(.footnote).foregroundStyle(.secondary)
            if examStart == nil {
                Button {
                    startExam(snap)
                } label: {
                    Label(r.readyForExam ? "Take the mock exam!" : "Try a practice exam", systemImage: "graduationcap.fill")
                        .frame(maxWidth: .infinity)
                }
                .glassButton(prominent: r.readyForExam, tint: r.readyForExam ? .green : nil)
                .voiceButton(r.readyForExam ? "Take the mock exam" : "Try a practice exam") { startExam(snap) }
            }
        }
        .padding(20)
        .glassPanel(cornerRadius: 28)
    }

    private func requirement(_ label: String, _ done: Int, _ total: Int, _ symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: done >= total ? "checkmark.circle.fill" : symbol)
                .foregroundStyle(done >= total ? .green : .secondary)
                .frame(width: 24)
            Text(label).font(.subheadline.weight(.semibold))
            Spacer()
            Text("\(done)/\(total)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    // MARK: Today

    private func todayCard(_ snap: StudioSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today's practice").font(.display(34))
                Spacer()
                Text(snap.minutesLeft == 0 ? "All done! 🎉" : "\(snap.doneToday) of \(snap.plan.count) done · about \(snap.minutesLeft) min left")
                    .font(.headline).foregroundStyle(.secondary)
            }
            ForEach(Array(snap.plan.enumerated()), id: \.element.id) { i, item in
                PracticeRow(item: item, isNext: snap.plan.firstIndex { !$0.done } == i) {
                    path.append(item.action.route)
                }
            }
        }
        .padding(24)
        .glassPanel(cornerRadius: 32)
    }

    // MARK: Homework

    private func homeworkCard(_ snap: StudioSnapshot) -> some View {
        let items = snap.homework.items
        let done = items.filter { Studio.isDone($0, records: snap.records) }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("This week's homework").font(.display(28))
                Spacer()
                Text("Week \(snap.week + 1) · \(done) of \(items.count) done").font(.headline).foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                let ok = Studio.isDone(item, records: snap.records)
                HStack(spacing: 12) {
                    Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(ok ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.headline).strikethrough(ok, color: .secondary)
                        Text(item.goal).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(label(item.kind)).font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                }
            }
            Text("New homework every week. Homework you finish early? Play it again, or explore the path.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(24)
        .glassPanel(cornerRadius: 32)
    }

    private func label(_ kind: Studio.Homework.Item.Kind) -> String {
        switch kind {
        case .newLesson: "NEW"
        case .polish: "POLISH"
        case .technique: "TECHNIQUE"
        case .listen: "LISTEN"
        }
    }

    /// A recital coming up: the countdown and today's rehearsal, first.
    private func recitalBanner(_ plan: RecitalPlan, records: [PlayRecord]) -> some View {
        let left = Recital.daysLeft(plan, now: Date())
        let tasks = Recital.today(plan, records: records, now: Date())
        let done = tasks.filter(\.done).count
        return Button { path.append(.recital) } label: {
            HStack(spacing: 18) {
                VStack(spacing: 0) {
                    Text(left == 0 ? "⭐️" : "\(left)").font(.display(44))
                    Text(left == 0 ? "TODAY" : (left == 1 ? "DAY" : "DAYS")).font(.caption.weight(.heavy))
                }
                .frame(width: 80)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.event).font(.display(26))
                    Text(LessonLibrary.lesson(plan.pieceID)?.title ?? "").font(.headline).foregroundStyle(.secondary)
                }
                Spacer()
                Text(done == tasks.count ? "Rehearsal done 🎉" : "Rehearsal: \(done) of \(tasks.count)")
                    .font(.headline)
                Image(systemName: "chevron.right").font(.title3.bold()).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .glassPanel(cornerRadius: 28, tint: .yellow)
        }
        .buttonStyle(.plain)
    }

    private var exploreRow: some View {
        ScrollView(.horizontal) { exploreButtons.padding(.vertical, 4) }
            .scrollIndicators(.hidden)
    }

    private var exploreButtons: some View {
        HStack(spacing: 14) {
            Button("All lessons (path)", systemImage: "map.fill") { path.append(.path) }.glassButton()
            Button("Song Book", systemImage: "book.fill") { path.append(.songBook) }.glassButton()
            Button("Arcade", systemImage: "gamecontroller.fill") { path.append(.arcade) }.glassButton()
            Button("Pattern Coach", systemImage: "chart.bar.xaxis") { path.append(.coach) }.glassButton()
            Button("Bug Hunt", systemImage: "ladybug.fill") { path.append(.bugs) }.glassButton()
            Button("Then & Now", systemImage: "waveform.circle.fill") { path.append(.thenAndNow) }.glassButton()
            Button("Melody Maker", systemImage: "music.quarternote.3") { path.append(.melodyMaker) }.glassButton()
            Button("Recital Prep", systemImage: "star.fill") { path.append(.recital) }.glassButton()
            Button("My Pieces", systemImage: "doc.richtext.fill") { path.append(.myPieces) }.glassButton()
            Button("Loud & Soft", systemImage: "speaker.wave.3.fill") { path.append(.dynamics) }.glassButton()
            Button("Theory", systemImage: "pencil.and.list.clipboard") { path.append(.theory) }.glassButton()
            Button("Concert", systemImage: "music.mic") { path.append(.concert) }.glassButton()
        }
        .font(.headline)
    }

    // MARK: Mock exam

    private static func examKey(_ id: UUID?, _ level: ExamLevel) -> String {
        "examStart-\(id?.uuidString ?? "none")-\(level.rawValue)"
    }

    private static func loadExamStart(_ id: UUID?, _ level: ExamLevel) -> Date? {
        (UserDefaults.standard.object(forKey: examKey(id, level)) as? Double).map(Date.init(timeIntervalSince1970:))
    }

    private func startExam(_ snap: StudioSnapshot) {
        let now = Date()
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.examKey(player.currentID, snap.level))
        examStart = now
    }

    private func cancelExam(_ snap: StudioSnapshot) {
        UserDefaults.standard.removeObject(forKey: Self.examKey(player.currentID, snap.level))
        examStart = nil
    }

    /// When every exam task has an attempt, mark it and save the result.
    private func checkExam(_ snap: StudioSnapshot) {
        guard let examStart, let result = MockExam.mark(snap.level, records: snap.records, since: examStart) else { return }
        let r = LessonResult(lessonID: MockExam.id(snap.level), playedAt: Date(), stars: result.passed ? 3 : 0,
                             accuracy: Double(result.total) / 100, wrongAttempts: 0, seconds: 0,
                             profileID: player.currentID, mode: "exam")
        r.score = result.total
        modelContext.insert(r)
        try? modelContext.save()
        cancelExam(snap)
        examResult = result
    }

    private func examCard(_ snap: StudioSnapshot, since: Date) -> some View {
        let tasks = MockExam.items(snap.level, records: snap.records.filter { $0.date < since })
        let recent = snap.records.filter { $0.date >= since }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Mock exam: \(snap.level.name)", systemImage: "graduationcap.fill").font(.display(30))
                Spacer()
                Button("Stop exam", role: .destructive) { cancelExam(snap) }.glassButton()
            }
            Text("Like the real thing: one go at each, at full speed. Do them in any order. Your first attempt counts.")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(Array(tasks.enumerated()), id: \.offset) { _, t in
                let attempted = attemptedSince(t.action, recent)
                PracticeRow(item: Studio.PracticeItem(kind: t.kind, title: t.title, detail: t.detail, minutes: t.minutes,
                                                      action: t.action, done: attempted),
                            isNext: false) {
                    path.append(t.action.route)
                }
            }
            Text("Marked like an RCM exam on notes and rhythm (out of 100: pieces 56, technique 24, ear 10, sight reading 10). A real examiner also listens for loud and soft, touch and phrasing.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(24)
        .glassPanel(cornerRadius: 32, tint: .yellow.opacity(0.3))
    }

    private func attemptedSince(_ action: Studio.PracticeItem.Action, _ recent: [PlayRecord]) -> Bool {
        switch action {
        case .play(let id, _): recent.contains { $0.lessonID == id && $0.mode == "play" && ($0.tempoPercent ?? 100) >= 100 }
        case .learn(let id), .drill(let id), .teach(let id): recent.contains { $0.lessonID == id }
        default: false
        }
    }
}

/// One thing to do today.
private struct PracticeRow: View {
    let item: Studio.PracticeItem
    let isNext: Bool
    let start: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().fill(item.done ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.primary.opacity(0.08)))
                Image(systemName: item.done ? "checkmark" : item.symbol)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(item.done ? .white : .primary)
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.title3.bold()).strikethrough(item.done, color: .secondary)
                Text(item.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text("\(item.minutes) min").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            Button(action: start) {
                Label(item.done ? "Again" : "Start", systemImage: item.done ? "arrow.counterclockwise" : "play.fill")
                    .frame(minWidth: 100)
            }
            .glassButton(prominent: isNext, tint: isNext ? .green : nil)
            .font(.headline)
            .modifier(NextVoice(enabled: isNext, action: start))
        }
        .padding(.vertical, 4)
        .opacity(item.done ? 0.75 : 1)
    }
}

/// Only the next thing to do answers to "Start".
private struct NextVoice: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if enabled { content.voiceButton("Start", action: action) } else { content }
    }
}

/// The exam result, with a certificate when it's a pass.
private struct ExamResultView: View {
    let level: ExamLevel
    let result: MockExam.Result
    let close: () -> Void
    @Environment(PlayerState.self) private var player

    var body: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 18) {
                Pip(mood: result.passed ? .cheering : .thinking, size: 130)
                Text(result.passed ? "Certificate: \(level.name)" : "Mock exam: \(level.name)").font(.display(40))
                if let name = player.name, result.passed {
                    Text("awarded to \(name)").font(.title2.italic()).foregroundStyle(.secondary)
                }
                Text("\(result.total) / 100").font(.display(64)).foregroundStyle(result.passed ? .green : .orange)
                Text(result.grade).font(.title2.bold())
                Grid(horizontalSpacing: 24, verticalSpacing: 6) {
                    row("Pieces", result.repertoire, 56)
                    row("Technique", result.technique, 24)
                    row("Ear tests", result.ear, 10)
                    row("Sight reading", result.sight, 10)
                }
                .font(.title3)
                Text(result.passed
                     ? "On to \(level.next?.name ?? "the next challenge")! Your homework will move up next week."
                     : "Nearly there. Your teacher will keep polishing with you. Try again when the checklist is full.")
                    .font(.headline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Done", systemImage: "checkmark", action: close)
                    .glassButton(prominent: true, tint: .green)
                    .controlSize(.extraLarge)
                    .voiceButton("Done", action: close)
            }
            .padding(44)
            .frame(maxWidth: 640)
            .glassPanel(cornerRadius: 44)
            ConfettiBurst(trigger: result.passed ? 1 : 0)
        }
    }

    private func row(_ label: String, _ got: Int, _ of: Int) -> some View {
        GridRow {
            Text(label).gridColumnAlignment(.leading)
            Text("\(got) / \(of)").monospacedDigit().gridColumnAlignment(.trailing)
        }
    }
}
