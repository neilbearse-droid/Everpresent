import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

extension CourseUnit {
    var color: Color {
        switch colorName {
        case "purple": .purple
        case "teal": .teal
        case "orange": .orange
        case "pink": .pink
        case "green": .green
        default: .blue
        }
    }
}

/// XP and goal helpers shared by the path and the finish screen.
@MainActor
enum DailyXP {
    static func today(_ results: [LessonResult], owner: (UUID?) -> Bool) -> Int {
        let start = Calendar.current.startOfDay(for: Date())
        return results.filter { $0.playedAt >= start && owner($0.profileID) }.reduce(0) { $0 + $1.xp }
    }
}

/// The learning path: units of lessons along a winding trail, Pip waiting
/// at the next one. Tap a lesson to start it with the teacher, or to
/// practise it the old ways (Learn and Play).
struct PathView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query private var results: [LessonResult]
    @Query private var logs: [PracticeLog]
    @AppStorage("unlockAllLessons") private var unlockAll = false
    @AppStorage("dailyXPGoal") private var goal = XP.dailyGoal
    @State private var selected: String?
    @State private var showCloset = false
    @State private var showTrophies = false
    @State private var showTimeMachine = false
    @AppStorage("pathShowRewards") private var showRewards = false
    @State private var claimBurst = 0
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Environment(\.modelContext) private var modelContext

    private let lessons = LessonLibrary.all

    var body: some View {
        let mine = results.filter { player.owns($0.profileID) }
        let progress = LessonProgress.byLesson(mine)
        let next = nextLessonID(progress)
        HStack(alignment: .top, spacing: 28) {
            ScrollView {
                sidebar(mine: mine, next: next)
                    .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
            .frame(width: 340)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 34) {
                        ForEach(Course.stages) { stage in
                            stageBanner(stage, progress: progress)
                            ForEach(stage.units) { unit in
                                unitSection(unit, progress: progress, next: next)
                                chestStop(unit, progress: progress, opened: Set(mine.map(\.lessonID)))
                            }
                        }
                        Spacer(minLength: 60)
                    }
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    // A little below centre, so the stage banner above isn't tucked under the title bar.
                    if let next { proxy.scrollTo(next, anchor: UnitPoint(x: 0.5, y: 0.6)) }
                }
            }
        }
        .padding(.horizontal, 28)
        .screenBackground(player.tint, bar: .visible)
        .sheet(isPresented: $showCloset) { ClosetView() }
        .sheet(isPresented: $showTrophies) { TrophyRoomView(earned: earnedBadges(mine)) }
        .sheet(isPresented: $showTimeMachine) {
            TimeMachineView(finished: Set(mine.filter { $0.stars > 0 }.map(\.lessonID)))
        }
        .overlay { ConfettiBurst(trigger: claimBurst).allowsHitTesting(false) }
        .navigationTitle("Lessons")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Sidebar

    private func sidebar(mine: [LessonResult], next: String?) -> some View {
        let byDay = PracticeStats.secondsByDay(logs.filter { player.owns($0.profileID) }.map { (date: $0.date, seconds: $0.seconds) })
        let streak = PracticeStats.streak(byDay)
        let minutes = Int((byDay[Calendar.current.startOfDay(for: Date())] ?? 0) / 60)
        let minuteGoal = 15
        let nextLesson = lessons.first { $0.id == next }
        let records = mine.map(\.record)
        return VStack(spacing: 18) {
            VStack(spacing: 4) {
                Pip(mood: minutes >= minuteGoal ? .cheering : .idle, size: 130)
                    .onTapGesture { showCloset = true }
                Text(minutes >= minuteGoal ? "Great practice today! 🎉" : greeting())
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 20)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Today at the piano", systemImage: "pianokeys").font(.headline)
                    Spacer()
                    Text("\(min(minutes, minuteGoal)) / \(minuteGoal) min").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                }
                GlassProgress(value: Double(minutes) / Double(minuteGoal), tint: player.tint)
                Label(streak == 1 ? "1 day in a row" : "\(streak) days in a row", systemImage: "flame.fill")
                    .foregroundStyle(streak > 0 ? Color.orange : Color.secondary)
                    .font(.headline)
            }
            .padding(20)
            .glassPanel(cornerRadius: 28)

            // The game layer: still there, but tucked away so the
            // music comes first.
            DisclosureGroup(isExpanded: $showRewards) {
                VStack(spacing: 18) {
                    LevelCard(level: PlayerLevel(xp: Game.totalXP(records)),
                              badges: earnedBadges(mine).count) { showTrophies = true }
                    QuestsCard(records: records, claimed: Set(mine.map(\.lessonID)),
                               claim: claim, claimAll: claimAllBonus)
                    if profiles.count >= 2 {
                        FamilyCupCard(profiles: profiles, results: results, currentID: player.currentID)
                    }
                }
                .padding(.top, 12)
            } label: {
                Label("Quests & rewards", systemImage: "trophy.fill").font(.headline)
            }
            .tint(.primary)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .glassPanel(cornerRadius: 24)

            Button {
                showTimeMachine = true
            } label: {
                let n = MusicHistory.collected(finishedLessons: Set(mine.filter { $0.stars > 0 }.map(\.lessonID))).count
                Label("Time Machine · \(n)/\(MusicHistory.all.count) cards", systemImage: "clock.arrow.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .glassButton(tint: .orange)
            .font(.headline)

            Button {
                path.append(.arcade)
            } label: {
                Label("Arcade", systemImage: "gamecontroller.fill").frame(maxWidth: .infinity)
            }
            .glassButton(tint: .purple)
            .font(.headline)

            Button {
                path.append(.songBook)
            } label: {
                Label("Song Book", systemImage: "book.fill").frame(maxWidth: .infinity)
            }
            .glassButton(tint: .teal)
            .font(.headline)

            Button {
                showCloset = true
            } label: {
                Label("Dress up \(player.buddy.name)", systemImage: "tshirt.fill").frame(maxWidth: .infinity)
            }
            .glassButton(tint: .pink)
            .font(.headline)

            if let nextLesson {
                Button {
                    path.append(.teach(nextLesson.id))
                } label: {
                    VStack(spacing: 4) {
                        Text("Continue").font(.display(28))
                        Text(nextLesson.title).font(.headline).opacity(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .glassButton(prominent: true, tint: .green)
                .controlSize(.extraLarge)
            }
            Spacer()
        }
    }

    private func earnedBadges(_ mine: [LessonResult]) -> Set<String> {
        let streak = Game.longestStreak(logs, owner: player.owns)
        return Set(Achievements.earned(AchievementFacts(records: mine.map(\.record), streak: streak)).map(\.id))
    }

    /// Claim a finished quest's XP (stored like a chest, as its own result).
    private func claim(_ q: Quest) {
        // The card may have been drawn before midnight: only pay out a quest
        // that is done *today*, and file it under today.
        let mine = results.filter { player.owns($0.profileID) }.map(\.record)
        let (today, before) = Game.split(mine)
        guard q.isDone(today: today, everBefore: before) else { return }
        insertReward(id: q.claimID(on: Date()), xp: q.reward)
    }

    private func claimAllBonus() {
        let now = Date()
        let claimed = Set(results.filter { player.owns($0.profileID) }.map(\.lessonID))
        guard DailyQuests.quests(on: now).allSatisfy({ claimed.contains($0.claimID(on: now)) }) else { return }
        insertReward(id: Game.allDoneID(on: Date()), xp: DailyQuests.allDoneBonus)
    }

    private func insertReward(id: String, xp: Int) {
        let mine = results.filter { player.owns($0.profileID) }
        guard !mine.contains(where: { $0.lessonID == id }) else { return }
        modelContext.insert(LessonResult(lessonID: id, playedAt: Date(), stars: 0, accuracy: 1, wrongAttempts: 0,
                                         seconds: 0, profileID: player.currentID, mode: "quest", xp: xp))
        try? modelContext.save()
        claimBurst += 1
    }

    private func greeting() -> String {
        let name = player.name.map { ", \($0)" } ?? ""
        return "Ready to play\(name)?"
    }

    // MARK: - Units and nodes

    /// The start of a stage: "First Steps", "Prep A", … "Level 3".
    private func stageBanner(_ stage: CourseStage, progress: [String: LessonProgress]) -> some View {
        let ids = stage.units.flatMap(\.lessonIDs)
        let done = ids.filter { (progress[$0]?.bestStars ?? 0) > 0 || player.skipped.contains($0) }.count
        return VStack(spacing: 8) {
            Text(stage.name.uppercased())
                .font(.system(size: 44, weight: .black, design: .rounded))
                .tracking(3)
            Text(stage.subtitle).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            GlassProgress(value: Double(done) / Double(max(1, ids.count)), tint: done == ids.count ? .yellow : .mint,
                          trailing: done == ids.count ? "Complete!" : "\(done)/\(ids.count)")
                .frame(maxWidth: 360)
        }
        .padding(.vertical, 24).padding(.horizontal, 40)
        .glassPanel(cornerRadius: 36)
        .padding(.top, 20)
    }

    private func unitSection(_ unit: CourseUnit, progress: [String: LessonProgress], next: String?) -> some View {
        VStack(spacing: 26) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("UNIT \(unit.id)").font(.caption.weight(.heavy)).opacity(0.8)
                    Text(unit.title).font(.display(30))
                    Text(unit.subtitle).font(.headline).opacity(0.85)
                }
                Spacer()
                let done = unit.lessonIDs.filter { (progress[$0]?.bestStars ?? 0) > 0 || player.skipped.contains($0) }.count
                Text("\(done)/\(unit.lessonIDs.count)")
                    .font(.title2.bold().monospacedDigit())
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .glassCapsule()
            }
            .foregroundStyle(.white)
            .padding(24)
            .background(unit.color.gradient, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .glassPanel(cornerRadius: 30, tint: unit.color)
            .frame(maxWidth: 620)

            ForEach(Array(unit.lessonIDs.enumerated()), id: \.element) { i, id in
                if let lesson = lessons.first(where: { $0.id == id }) {
                    let state = nodeState(id, progress: progress, next: next)
                    PathNode(lesson: lesson, unit: unit, state: state, stars: progress[id]?.bestStars ?? 0,
                             isSelected: Binding(get: { selected == id }, set: { selected = $0 ? id : nil }),
                             start: { selected = nil; path.append(.teach(id)) },
                             learn: { selected = nil; path.append(.learn(id)) },
                             play: { selected = nil; path.append(.play(id, 75)) })
                        // Wind left and right like a trail.
                        .offset(x: sin(Double(i) * 1.1 + Double(unit.id)) * 130)
                        .id(id)
                }
            }
        }
    }

    /// The treasure chest at the end of each unit.
    @ViewBuilder
    private func chestStop(_ unit: CourseUnit, progress: [String: LessonProgress], opened: Set<String>) -> some View {
        let done = unit.lessonIDs.allSatisfy { (progress[$0]?.bestStars ?? 0) > 0 }
        let isOpen = opened.contains(Treasure.chestID(unit: unit.id))
        Group {
            if done && !isOpen {
                TreasureChest(unit: unit.id) { open(unit.id) }
                    .frame(maxWidth: 440)
            } else {
                Label(isOpen ? "Unit \(unit.id) treasure found" : "Finish Unit \(unit.id) for treasure",
                      systemImage: isOpen ? "checkmark.seal.fill" : "lock.fill")
                    .font(.headline)
                    .foregroundStyle(isOpen ? Color.yellow : Color.secondary)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .glassCapsule()
            }
        }
    }

    private func open(_ unit: Int) {
        Task {
            // Let the lid fly open and the confetti fall first.
            try? await Task.sleep(for: .seconds(2))
            save(unit)
        }
    }

    private func save(_ unit: Int) {
        // Opening takes 2 s of animation: a second tap (or a trip away and
        // back) in that time must not pay out the chest twice.
        let id = Treasure.chestID(unit: unit)
        guard !results.contains(where: { player.owns($0.profileID) && $0.lessonID == id }) else { return }
        modelContext.insert(LessonResult(lessonID: Treasure.chestID(unit: unit), playedAt: Date(), stars: 0,
                                         accuracy: 1, wrongAttempts: 0, seconds: 0,
                                         profileID: player.currentID, mode: "chest", xp: Treasure.chestXP))
        try? modelContext.save()
    }

    enum NodeState { case locked, open, current, done }

    private func nodeState(_ id: String, progress: [String: LessonProgress], next: String?) -> NodeState {
        if (progress[id]?.bestStars ?? 0) > 0 { return id == next ? .current : .done }
        if id == next { return .current }
        // Shown by the skills check: open, and marked as already known.
        if player.skipped.contains(id) { return .done }
        guard let i = lessons.firstIndex(where: { $0.id == id }) else { return .locked }
        let prev = lessons[max(0, i - 1)].id
        if unlockAll || i == 0 || (progress[prev]?.bestStars ?? 0) > 0 || player.skipped.contains(prev) { return .open }
        return .locked
    }

    /// The first lesson without any stars yet.
    private func nextLessonID(_ progress: [String: LessonProgress]) -> String? {
        let skipped = player.skipped
        return lessons.first { (progress[$0.id]?.bestStars ?? 0) == 0 && !skipped.contains($0.id) }?.id ?? lessons.last?.id
    }
}

/// One stop on the path.
private struct PathNode: View {
    let lesson: Lesson
    let unit: CourseUnit
    let state: PathView.NodeState
    let stars: Int
    @Binding var isSelected: Bool
    let start: () -> Void
    let learn: () -> Void
    let play: () -> Void

    @State private var pulse = false

    var body: some View {
        let boss = Course.isBoss(lesson.id)
        let size: CGFloat = (state == .current ? 104 : 88) + (boss ? 18 : 0)
        VStack(spacing: 8) {
            if boss && state != .current {
                Label("BOSS SONG", systemImage: "crown.fill")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(state == .locked ? Color.secondary : Color.yellow)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassCapsule(tint: state == .locked ? nil : .purple.opacity(0.4))
            }
            if state == .current {
                Text(Course.isBoss(lesson.id) ? "BOSS SONG" : "START")
                    .font(.headline.weight(.heavy))
                    .foregroundStyle(unit.color)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .glassCapsule()
                    .offset(y: pulse ? -4 : 2)
            }
            Button {
                if state != .locked { isSelected = true }
            } label: {
                ZStack {
                    if state == .current {
                        Circle()
                            .stroke(unit.color.opacity(0.45), lineWidth: 8)
                            .frame(width: size + 26, height: size + 26)
                            .scaleEffect(pulse ? 1.08 : 0.96)
                    }
                    Circle()
                        .fill(fill.gradient)
                        .frame(width: size, height: size)
                        .shadow(color: fill.opacity(0.5), radius: state == .locked ? 0 : 12, y: 6)
                        .overlay {
                            Circle().stroke(.white.opacity(0.5), lineWidth: 3).padding(3)
                        }
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.38, weight: .heavy))
                        .foregroundStyle(.white)
                        .symbolEffect(.bounce, value: isSelected)
                }
                .glassCapsule(tint: state == .locked ? nil : fill, interactive: state != .locked)
            }
            .buttonStyle(PressScale())
            .disabled(state == .locked)
            .accessibilityLabel("\(lesson.title), \(stateDescription)")
            .popover(isPresented: $isSelected, arrowEdge: .trailing) {
                LessonPopover(lesson: lesson, unit: unit, stars: stars, start: start, learn: learn, play: play)
            }

            if stars > 0 {
                StarsView(count: stars, size: 18)
            }
            Text(lesson.title)
                .font(.headline)
                .foregroundStyle(state == .locked ? .secondary : .primary)
            Text(lesson.lessonKind == .learn ? "NEW IDEA" : (lesson.lessonKind == .practice ? "PRACTICE" : "SONG"))
                .font(.caption2.weight(.heavy))
                .tracking(1)
                .foregroundStyle(.secondary)
        }
        .overlay(alignment: .leading) {
            if state == .current {
                Pip(mood: .idle, size: 92)
                    .offset(x: -130, y: 10)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            guard state == .current else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    private var fill: Color {
        switch state {
        case .locked: Color.gray.opacity(0.55)
        case .done: Color.yellow
        default: unit.color
        }
    }

    private var symbol: String {
        switch state {
        case .locked: "lock.fill"
        case .done: stars == 3 ? "crown.fill" : "checkmark"
        case .current, .open: Course.isBoss(lesson.id) ? "crown.fill" : kindSymbol
        }
    }

    private var kindSymbol: String {
        switch lesson.lessonKind {
        case .learn: "lightbulb.fill"
        case .practice: "dumbbell.fill"
        case .song: "music.note"
        }
    }

    private var stateDescription: String {
        switch state {
        case .locked: "locked"
        case .done: "\(stars) stars"
        case .current: "next up"
        case .open: "open"
        }
    }
}

private struct LessonPopover: View {
    @Environment(PlayerState.self) private var player
    let lesson: Lesson
    let unit: CourseUnit
    let stars: Int
    let start: () -> Void
    let learn: () -> Void
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("UNIT \(unit.id) · LESSON \(lesson.order)")
                .font(.caption.weight(.heavy)).foregroundStyle(unit.color)
            Text(lesson.title).font(.display(30))
            Text(lesson.summary).font(.title3).foregroundStyle(.secondary)
            if stars > 0 { StarsView(count: stars, size: 24) }
            Button(action: start) {
                Label(stars > 0 ? "Play with \(player.buddy.name) again" : "Start with \(player.buddy.name)", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .glassButton(prominent: true, tint: unit.color)
            .controlSize(.extraLarge)
            .font(.title3.bold())
            HStack(spacing: 12) {
                Button("Practise slowly", systemImage: "tortoise.fill", action: learn)
                    .glassButton()
                Button("Play in time", systemImage: "metronome.fill", action: play)
                    .glassButton()
            }
            .font(.headline)
        }
        .padding(28)
        .frame(width: 400)
        .presentationCompactAdaptation(.popover)
    }
}
