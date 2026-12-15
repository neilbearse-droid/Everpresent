import PianoLessons
import SwiftUI

/// Pattern Coach: what the app has learned about how this player slips,
/// skill by skill, with a fresh drill for each weak spot.
struct PatternCoachView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @State private var attempts: [SkillAttempt] = []

    var body: some View {
        let now = Date()
        let model = SkillCoach.model(attempts, now: now)
        let focus = SkillCoach.focus(attempts, now: now, limit: 3)
        let seen = Skill.allCases.compactMap { model[$0] }.filter { $0.evidence > 0 }
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 18) {
                Pip(mood: focus.isEmpty ? .cheering : .talking, size: 140)
                SpeechBubble(text: speech(focus: focus, seen: seen))
                    .font(.title3)
                if let strong = SkillCoach.strengths(attempts, now: now).first {
                    VStack(spacing: 4) {
                        Image(systemName: strong.skill.symbol).font(.largeTitle)
                        Text("STRONGEST").font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                        Text(strong.skill.title).font(.title3.bold())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .glassPanel(cornerRadius: 28, tint: .green)
                }
                Spacer(minLength: 0)
            }
            .frame(width: 380)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Pattern Coach").font(.display(34))
                    Text("I watch every note you play and look for patterns, like a teacher would. Then I make practice just for you.")
                        .font(.headline).foregroundStyle(.secondary)
                    ForEach(Array(focus.enumerated()), id: \.element.skill) { i, state in
                        focusCard(state, first: i == 0)
                    }
                    if !seen.isEmpty {
                        Text("YOUR SKILLS").font(.caption.weight(.heavy)).foregroundStyle(.secondary).padding(.top, 10)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                            ForEach(seen.sorted { $0.mastery > $1.mastery }, id: \.skill) { meter($0) }
                        }
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Pattern Coach")
        .onAppear { attempts = SkillStore.load(player.currentID) }
    }

    private func speech(focus: [SkillState], seen: [SkillState]) -> String {
        if let top = focus.first { return top.skill.noticed }
        if seen.isEmpty { return "Play a few lessons and I'll start spotting patterns in how you play." }
        return "No patterns to fix right now. Your playing is looking steady. Keep it up!"
    }

    private func focusCard(_ state: SkillState, first: Bool) -> some View {
        let key = state.skill == .keySignature ? SkillCoach.usualKey(for: state.skill, in: attempts) : 0
        let id = SkillCoach.id(state.skill, key: key, day: Studio.dayKey(Date(), calendar: .current))
        let go = { path.append(state.skill.isTiming ? .play(id, 75) : .learn(id)) }
        return HStack(spacing: 14) {
            Image(systemName: state.skill.symbol).font(.title).foregroundStyle(.orange).frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.skill.title).font(.title3.bold())
                Text("\(state.recentSlips) slips in the last 3 weeks · \(Int((state.mastery * 100).rounded()))% solid")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Practise it", systemImage: "target", action: go)
                .glassButton(prominent: first, tint: first ? .orange : nil)
                .voiceButton("Practise it", enabled: first, action: go)
        }
        .font(.headline)
        .padding(18)
        .glassPanel(cornerRadius: 24)
    }

    private func meter(_ state: SkillState) -> some View {
        HStack(spacing: 12) {
            Image(systemName: state.skill.symbol).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(state.skill.title).font(.subheadline.bold())
                ProgressView(value: state.mastery)
                    .tint(state.mastery >= 0.8 ? .green : (state.mastery >= 0.6 ? .yellow : .orange))
            }
        }
        .padding(14)
        .glassPanel(cornerRadius: 18)
    }
}

/// The Studio's "today's focus" card, shown when the coach has spotted a pattern.
struct CoachFocusCard: View {
    let state: SkillState
    let lessonID: String
    @Binding var path: [Route]

    var body: some View {
        Button { path.append(.coach) } label: {
            HStack(spacing: 18) {
                Image(systemName: state.skill.symbol).font(.system(size: 36)).frame(width: 80)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Coach's focus: \(state.skill.title)").font(.display(24))
                    Text(state.skill.noticed).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.title3.bold()).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .glassPanel(cornerRadius: 28, tint: .orange)
        }
        .buttonStyle(.plain)
    }
}
