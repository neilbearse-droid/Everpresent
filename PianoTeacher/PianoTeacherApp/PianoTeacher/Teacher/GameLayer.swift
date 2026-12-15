import PianoLessons
import SwiftData
import SwiftUI

// The game layer on screen: level ring, daily quests, the Family Cup and
// the trophy room. The rules live in PianoLessons/Gamification.swift.

/// Helpers that turn stored results into game state for one player.
@MainActor
enum Game {
    static func records(_ results: [LessonResult], owner: (UUID?) -> Bool) -> [PlayRecord] {
        results.filter { owner($0.profileID) }.map(\.record)
    }

    static func totalXP(_ records: [PlayRecord]) -> Int { records.reduce(0) { $0 + $1.xp } }

    static func streak(_ logs: [PracticeLog], owner: (UUID?) -> Bool) -> Int {
        let mine = logs.filter { owner($0.profileID) }.map { (date: $0.date, seconds: $0.seconds) }
        return PracticeStats.streak(PracticeStats.secondsByDay(mine))
    }

    /// Longest streak ever: for streak badges, which must not vanish after a day off.
    static func longestStreak(_ logs: [PracticeLog], owner: (UUID?) -> Bool) -> Int {
        let mine = logs.filter { owner($0.profileID) }.map { (date: $0.date, seconds: $0.seconds) }
        return PracticeStats.longestStreak(PracticeStats.secondsByDay(mine))
    }

    /// Today's plays, and everything before today.
    static func split(_ records: [PlayRecord], now: Date = Date()) -> (today: [PlayRecord], before: [PlayRecord]) {
        let start = Calendar.current.startOfDay(for: now)
        return (records.filter { $0.date >= start }, records.filter { $0.date < start })
    }

    static func allDoneID(on day: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        return "quest-\(f.string(from: day))-all"
    }
}

extension Achievement {
    var tierColor: Color {
        switch tier {
        case 3: .yellow
        case 2: Color(white: 0.8)
        default: .orange
        }
    }
}

// MARK: - Level

/// A ring that fills as the player climbs to the next level.
struct LevelRing: View {
    let level: PlayerLevel
    var size: CGFloat = 74

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: size * 0.1)
            Circle()
                .trim(from: 0, to: max(0.02, level.progress))
                .stroke(AngularGradient(colors: [.cyan, .purple, .pink, .cyan], center: .center),
                        style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: -2) {
                Text("LV").font(.system(size: size * 0.16, weight: .heavy, design: .rounded)).opacity(0.7)
                Text("\(level.level)").font(.system(size: size * 0.38, weight: .black, design: .rounded))
                    .contentTransition(.numericText())
            }
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.6), value: level.progress)
    }
}

struct LevelCard: View {
    let level: PlayerLevel
    let badges: Int
    let openTrophies: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            LevelRing(level: level)
            VStack(alignment: .leading, spacing: 4) {
                Text(level.title).font(.display(24))
                Text("\(level.needed - level.into) XP to level \(level.level + 1)")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Button(action: openTrophies) {
                    Label("\(badges) / \(Achievements.all.count) badges", systemImage: "trophy.fill")
                        .font(.subheadline.bold())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.yellow)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .glassPanel(cornerRadius: 28)
    }
}

// MARK: - Quests

struct QuestsCard: View {
    @Environment(PlayerState.self) private var player
    let records: [PlayRecord]
    let claimed: Set<String>
    let claim: (Quest) -> Void
    let claimAll: () -> Void

    var body: some View {
        let now = Date()
        let quests = DailyQuests.quests(on: now)
        let (today, before) = Game.split(records, now: now)
        let allClaimed = quests.allSatisfy { claimed.contains($0.claimID(on: now)) }
        let bonusClaimed = claimed.contains(Game.allDoneID(on: now))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Daily quests", systemImage: "scroll.fill").font(.headline)
                Spacer()
                Text(timeLeft(now)).font(.caption.bold()).foregroundStyle(.secondary)
            }
            ForEach(quests) { q in
                row(q, progress: q.progress(today: today, everBefore: before),
                    isClaimed: claimed.contains(q.claimID(on: now)))
            }
            if allClaimed && !bonusClaimed {
                Button(action: claimAll) {
                    Label("All done! Open bonus +\(DailyQuests.allDoneBonus) XP", systemImage: "gift.fill")
                        .frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true, tint: .purple)
                .symbolEffect(.bounce, options: .repeating)
            } else if bonusClaimed {
                Label("Quest master today!", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.bold()).foregroundStyle(.green)
            }
        }
        .padding(18)
        .glassPanel(cornerRadius: 28)
    }

    private func row(_ q: Quest, progress: Int, isClaimed: Bool) -> some View {
        let done = progress >= q.target
        return HStack(spacing: 12) {
            Image(systemName: q.symbol)
                .font(.title3)
                .frame(width: 34)
                .foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(q.title.buddied(player.buddy)).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                GlassProgress(value: Double(progress) / Double(q.target), tint: done ? .green : .orange)
            }
            if isClaimed {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
            } else if done {
                Button("+\(q.reward)") { claim(q) }
                    .font(.subheadline.bold())
                    .glassButton(prominent: true, tint: .yellow)
                    .symbolEffect(.bounce, options: .repeating)
            } else {
                Text("\(progress)/\(q.target)").font(.caption.monospacedDigit().bold()).foregroundStyle(.secondary)
            }
        }
    }

    private func timeLeft(_ now: Date) -> String {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now
        let hours = max(0, Int(end.timeIntervalSince(now) / 3600))
        return hours >= 1 ? "\(hours)h left" : "under 1h left"
    }
}

// MARK: - Family Cup

struct FamilyCupCard: View {
    let profiles: [Profile]
    let results: [LessonResult]
    let currentID: UUID?

    var body: some View {
        let byPlayer = Dictionary(uniqueKeysWithValues: profiles.map { p in
            (p.profileID, results.filter { $0.profileID == p.profileID }.map(\.record))
        })
        let standings = FamilyCup.standings(byPlayer)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Family Cup", systemImage: "trophy.fill").font(.headline).foregroundStyle(.yellow)
                Spacer()
                Text("this week").font(.caption.bold()).foregroundStyle(.secondary)
            }
            ForEach(standings, id: \.playerID) { s in
                if let p = profiles.first(where: { $0.profileID == s.playerID }) {
                    HStack(spacing: 10) {
                        Text(s.rank == 1 && s.xp > 0 ? "👑" : "\(s.rank)")
                            .font(.headline).frame(width: 30)
                        Circle().fill(p.color).frame(width: 14, height: 14)
                        Text(p.name).font(.subheadline.bold())
                            .foregroundStyle(p.profileID == currentID ? Color.primary : Color.secondary)
                        Spacer()
                        Text("\(s.xp) XP").font(.subheadline.monospacedDigit().bold())
                    }
                }
            }
        }
        .padding(18)
        .glassPanel(cornerRadius: 28)
    }
}

// MARK: - Trophy room

struct TrophyRoomView: View {
    @Environment(PlayerState.self) private var player
    let earned: Set<String>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 18)], spacing: 18) {
                    ForEach(Achievements.all) { a in
                        let got = earned.contains(a.id)
                        VStack(spacing: 10) {
                            ZStack {
                                Circle().fill(got ? a.tierColor.opacity(0.35) : Color.white.opacity(0.1))
                                Image(systemName: got ? a.symbol : "lock.fill")
                                    .font(.system(size: 40, weight: .bold))
                                    .foregroundStyle(got ? a.tierColor : Color.secondary)
                            }
                            .frame(width: 96, height: 96)
                            .overlay(Circle().stroke(got ? a.tierColor : Color.clear, lineWidth: 3))
                            Text(a.title).font(.headline)
                            Text(a.detail.buddied(player.buddy)).font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, minHeight: 210)
                        .glassPanel(cornerRadius: 26)
                        .opacity(got ? 1 : 0.7)
                    }
                }
                .padding(24)
            }
            .navigationTitle("Trophy Room · \(earned.count)/\(Achievements.all.count)")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

// MARK: - Lesson-end rewards

/// What a lesson unlocked in the game layer, for the finish screen.
struct GameRewards {
    var levelBefore = PlayerLevel(xp: 0)
    var levelAfter = PlayerLevel(xp: 0)
    var badges: [Achievement] = []
    var questsReady: [Quest] = []
    var leveledUp: Bool { levelAfter.level > levelBefore.level }
}

/// A compact strip on the finish screen: level bar, new badges, quests.
struct GameRewardsStrip: View {
    let rewards: GameRewards
    @State private var shown: PlayerLevel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                LevelRing(level: shown ?? rewards.levelBefore, size: 58)
                VStack(alignment: .leading, spacing: 2) {
                    if rewards.leveledUp {
                        Text("LEVEL UP!").font(.caption.weight(.black)).foregroundStyle(.pink)
                            .symbolEffect(.bounce)
                    }
                    Text(rewards.levelAfter.title).font(.display(24))
                }
            }
            if !rewards.badges.isEmpty || !rewards.questsReady.isEmpty {
                HStack(spacing: 10) {
                    ForEach(rewards.badges) { a in
                        Label(a.title, systemImage: a.symbol)
                            .font(.subheadline.bold())
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .glassCapsule(tint: a.tierColor)
                    }
                    ForEach(rewards.questsReady) { q in
                        Label("Quest done!", systemImage: q.symbol)
                            .font(.subheadline.bold())
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .glassCapsule(tint: .orange)
                    }
                }
            }
        }
        .task {
            shown = rewards.levelBefore
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(.spring(duration: 0.8, bounce: 0.4)) { shown = rewards.levelAfter }
        }
    }
}
