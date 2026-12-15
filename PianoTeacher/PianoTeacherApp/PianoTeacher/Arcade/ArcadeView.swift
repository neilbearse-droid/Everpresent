import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

// The Arcade: quick games played on the real piano. Rules live in
// PianoLessons/Arcade.swift; these are the screens.

/// Everyone's best scores, worked out from saved results.
@MainActor
struct ArcadeBoard {
    struct Entry: Identifiable {
        var id: UUID
        var name: String
        var color: Color
        var best: Int
    }

    let results: [LessonResult]
    let profiles: [Profile]

    func records(for id: UUID?) -> [PlayRecord] {
        results.filter { $0.mode == "arcade" && $0.profileID == id }.map(\.record)
    }

    func best(_ game: ArcadeGame, for id: UUID?) -> Int {
        ArcadeRecords.best(game, in: records(for: id))
    }

    /// The family leaderboard for one game, best first.
    func leaderboard(_ game: ArcadeGame) -> [Entry] {
        profiles.map { p in
            Entry(id: p.profileID, name: p.name, color: p.color, best: best(game, for: p.profileID))
        }
        .sorted { $0.best > $1.best }
    }

    /// The best score of anyone but `me`, with their name.
    func rival(_ game: ArcadeGame, me: UUID?) -> (name: String, score: Int)? {
        let others = leaderboard(game).filter { $0.id != me && $0.best > 0 }
        guard let top = others.first else { return nil }
        return (top.name, top.best)
    }
}

extension Int {
    var medalColor: Color {
        switch self {
        case 3: .yellow
        case 2: Color(white: 0.82)
        case 1: .orange
        default: .secondary
        }
    }
}

/// A medal: a filled circle with a star, or an empty ring for none.
struct MedalBadge: View {
    let medal: Int
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            Circle()
                .fill(medal > 0 ? AnyShapeStyle(medal.medalColor.gradient) : AnyShapeStyle(.white.opacity(0.12)))
            Image(systemName: medal > 0 ? "star.fill" : "star")
                .font(.system(size: size * 0.45, weight: .black))
                .foregroundStyle(medal > 0 ? Color.white : Color.secondary)
        }
        .frame(width: size, height: size)
        .shadow(color: medal > 0 ? medal.medalColor.opacity(0.6) : .clear, radius: 6)
        .accessibilityLabel(MedalName.name(medal))
    }
}

// MARK: - Hub

struct ArcadeView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var results: [LessonResult]

    var body: some View {
        let board = ArcadeBoard(results: results, profiles: profiles)
        let finished = Set(results.filter { player.owns($0.profileID) && $0.stars > 0 }.map(\.lessonID))
        let pool = ArcadeNotes.pool(finishedLessons: finished)
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Label("Arcade", systemImage: "gamecontroller.fill")
                    .font(.display(56))
                    .foregroundStyle(LinearGradient(colors: [.pink, .orange, .yellow], startPoint: .leading, endPoint: .trailing))
                Text("Quick games on the real piano. Beat your best, then beat your family's.")
                    .font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            GlassGroup(spacing: 22) {
                HStack(alignment: .top, spacing: 22) {
                    ForEach(ArcadeGame.allCases) { game in
                        GameCard(game: game, board: board, me: player.currentID,
                                 detail: game == .noteRush ? "Notes: \(pool.name)" : "Keys: \(ArcadeNotes.pipSaysKeys(finishedLessons: finished).count) to remember from") {
                            path.append(game == .noteRush ? .noteRush : .pipSays)
                        }
                    }
                }
            }
            Button { path.append(.detective) } label: {
                HStack(spacing: 18) {
                    Text("🕵️").font(.system(size: 50))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ear Detective").font(.display(30))
                        Text("\(player.buddy.name) plays a mystery tune. Work it out on the piano by ear!")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.title2.bold())
                }
                .padding(20)
            }
            .buttonStyle(.plain)
            .glassPanel(cornerRadius: 28, tint: .indigo)
            .voiceButton("Ear Detective") { path.append(.detective) }
            HStack(spacing: 16) {
                Text("New notes join the games as you learn them on the path.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    path.append(.findTheNote)
                } label: {
                    Label("Warm up: Find the Note (no timer)", systemImage: "music.note")
                }
                .glassButton(tint: .blue)
                .font(.subheadline.bold())
            }
            Spacer(minLength: 0)
        }
        .padding(32)
        .screenBackground(player.tint)
        .navigationTitle("Arcade")
    }
}

private struct GameCard: View {
    @Environment(PlayerState.self) private var player
    let game: ArcadeGame
    let board: ArcadeBoard
    let me: UUID?
    let detail: String
    let play: () -> Void

    private var playLabel: String { "Play \(game.title.buddied(player.buddy))" }

    var body: some View {
        let mine = board.best(game, for: me)
        let medal = game.medal(for: mine)
        let leaders = board.leaderboard(game)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: game.symbol)
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(game == .noteRush ? Color.yellow : Color.mint)
                    .frame(width: 64, height: 64)
                    .glassPanel(cornerRadius: 20, tint: game == .noteRush ? .orange : .teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.title.buddied(player.buddy)).font(.display(32))
                    Text(game.pitch.buddied(player.buddy)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 12) {
                MedalBadge(medal: medal, size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your best").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(mine > 0 ? "\(mine) \(game.unit)" : "Not played yet").font(.title3.bold())
                }
                Spacer()
                if let next = game.nextMedal(after: mine) {
                    Text("\(MedalName.name(game.medal(for: next))) at \(next)")
                        .font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .glassCapsule()
                }
            }
            if leaders.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Family leaderboard", systemImage: "trophy.fill").font(.caption.bold()).foregroundStyle(.yellow)
                    ForEach(Array(leaders.enumerated()), id: \.element.id) { i, e in
                        HStack {
                            Text(i == 0 && e.best > 0 ? "👑" : "\(i + 1).").frame(width: 28, alignment: .leading)
                            Circle().fill(e.color).frame(width: 12, height: 12)
                            Text(e.name).font(.headline)
                            Spacer()
                            Text(e.best > 0 ? "\(e.best)" : "–").font(.headline.monospacedDigit())
                        }
                    }
                }
                .padding(14)
                .glassPanel(cornerRadius: 18)
            }
            Text(detail).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            Button(action: play) {
                Label(playLabel, systemImage: "play.fill").font(.title2.bold()).frame(maxWidth: .infinity)
            }
            .glassButton(prominent: true, tint: game == .noteRush ? .orange : .teal)
            .voiceButton(playLabel, action: play)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(cornerRadius: 32)
    }
}

// MARK: - Countdown

/// "3, 2, 1, GO!" before a game starts.
struct ArcadeCountdown: View {
    let onDone: () -> Void
    @State private var count = 3

    var body: some View {
        Text(count > 0 ? "\(count)" : "GO!")
            .font(.display(160))
            .foregroundStyle(LinearGradient(colors: [.yellow, .orange, .pink], startPoint: .top, endPoint: .bottom))
            .shadow(color: .orange.opacity(0.5), radius: 20)
            .contentTransition(.numericText(countsDown: true))
            .id(count)
            .transition(.scale(scale: 1.6).combined(with: .opacity))
            .task {
                // Leaving during "3, 2, 1" cancels this task: don't start a game nobody's playing.
                for _ in 0..<3 {
                    try? await Task.sleep(for: .milliseconds(700))
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(duration: 0.35)) { count -= 1 }
                }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                onDone()
            }
    }
}

// MARK: - Finish

/// What one game earned, shown at the end.
struct ArcadeOutcome {
    var game: ArcadeGame
    var score: Int
    var previousBest: Int
    var rival: (name: String, score: Int)?
    var xp: Int
    var rewards: GameRewards
    var detail: String

    var medal: Int { game.medal(for: score) }
    var isRecord: Bool { score > previousBest && score > 0 }
}

struct ArcadeFinishView: View {
    let outcome: ArcadeOutcome
    let again: () -> Void
    let done: () -> Void
    @State private var confetti = 0

    var body: some View {
        VStack(spacing: 18) {
            if outcome.isRecord {
                Text(outcome.previousBest > 0 ? "NEW RECORD!" : "FIRST SCORE!")
                    .font(.display(30))
                    .foregroundStyle(.pink)
                    .symbolEffect(.bounce)
            }
            HStack(spacing: 20) {
                MedalBadge(medal: outcome.medal, size: 84)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(outcome.score)")
                        .font(.display(84))
                        .contentTransition(.numericText())
                    Text("\(outcome.game.unit) · \(MedalName.name(outcome.medal))")
                        .font(.title3.bold()).foregroundStyle(.secondary)
                }
            }
            Text(outcome.detail).font(.headline).foregroundStyle(.secondary)
            if let line = rivalLine {
                Label(line.text, systemImage: line.beat ? "crown.fill" : "flag.checkered")
                    .font(.headline)
                    .foregroundStyle(line.beat ? Color.yellow : Color.primary)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassCapsule(tint: line.beat ? .yellow : nil)
            }
            if let next = outcome.game.nextMedal(after: outcome.score) {
                Text("\(next - outcome.score) more for \(MedalName.name(outcome.game.medal(for: next)))")
                    .font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            Label("+\(outcome.xp) XP", systemImage: "bolt.fill")
                .font(.title2.bold()).foregroundStyle(.yellow)
            GameRewardsStrip(rewards: outcome.rewards)
                .frame(maxWidth: 520)
            HStack(spacing: 16) {
                Button(action: done) { Label("Done", systemImage: "checkmark").frame(minWidth: 140) }
                    .glassButton()
                    .voiceButton("Done", action: done)
                Button(action: again) { Label("Play again", systemImage: "arrow.clockwise").frame(minWidth: 180) }
                    .glassButton(prominent: true, tint: .orange)
                    .voiceButton("Play again", action: again)
            }
            .font(.title3.bold())
        }
        .padding(36)
        .glassPanel(cornerRadius: 40)
        .overlay { ConfettiBurst(trigger: confetti) }
        .onAppear { if outcome.isRecord || outcome.medal > 0 { confetti += 1 } }
    }

    private var rivalLine: (text: String, beat: Bool)? {
        guard let r = outcome.rival else { return nil }
        if outcome.score > r.score { return ("You beat \(r.name)'s \(r.score)!", true) }
        if outcome.score == r.score { return ("Tied with \(r.name) at \(r.score)!", true) }
        return ("\(r.score - outcome.score) more to beat \(r.name)", false)
    }
}

// MARK: - Saving

@MainActor
enum ArcadeSaver {
    /// Saves one game and works out what it earned.
    static func finish(_ game: ArcadeGame, score: Int, accuracy: Double, seconds: Double, bestStreak: Int,
                       detail: String, results: [LessonResult], profiles: [Profile], logs: [PracticeLog],
                       player: PlayerState, context: ModelContext) -> ArcadeOutcome {
        let board = ArcadeBoard(results: results, profiles: profiles)
        let previous = board.best(game, for: player.currentID)
        let rival = board.rival(game, me: player.currentID)
        let xp = game.xp(for: score)
        let mine = results.filter { player.owns($0.profileID) }
        let before = mine.map(\.record)
        let now = PlayRecord(lessonID: game.rawValue, date: Date(), stars: game.medal(for: score), accuracy: accuracy,
                             xp: xp, mode: "arcade", bestCombo: bestStreak, seconds: seconds, score: score)
        let after = before + [now]
        let streak = Game.longestStreak(logs, owner: player.owns)
        var rewards = GameRewards()
        rewards.levelBefore = PlayerLevel(xp: Game.totalXP(before))
        rewards.levelAfter = PlayerLevel(xp: Game.totalXP(after))
        rewards.badges = Achievements.newlyEarned(before: AchievementFacts(records: before, streak: streak),
                                                  after: AchievementFacts(records: after, streak: max(streak, 1)))
        let (todayBefore, older) = Game.split(before)
        rewards.questsReady = DailyQuests.quests(on: Date()).filter {
            !$0.isDone(today: todayBefore, everBefore: older) && $0.isDone(today: todayBefore + [now], everBefore: older)
        }

        let result = LessonResult(lessonID: game.rawValue, playedAt: Date(), stars: game.medal(for: score),
                                  accuracy: accuracy, wrongAttempts: 0, seconds: seconds,
                                  profileID: player.currentID, mode: "arcade", xp: xp)
        result.score = score
        result.bestCombo = bestStreak
        context.insert(result)
        try? context.save()

        return ArcadeOutcome(game: game, score: score, previousBest: previous, rival: rival, xp: xp,
                             rewards: rewards, detail: detail)
    }
}
