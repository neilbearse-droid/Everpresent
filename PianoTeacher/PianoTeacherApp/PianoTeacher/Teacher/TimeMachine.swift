import PianoLessons
import SwiftData
import SwiftUI

// Music history on screen: the story card before a song, the card you
// collect after it, and the Time Machine, a timeline of every card.

extension Era {
    var color: Color {
        switch self {
        case .baroque: .orange
        case .classical: .blue
        case .romantic: .purple
        case .folk: .green
        case .american: .pink
        case .modern: .teal
        }
    }

    var symbol: String {
        switch self {
        case .baroque: "building.columns.fill"
        case .classical: "music.quarternote.3"
        case .romantic: "mountain.2.fill"
        case .folk: "leaf.fill"
        case .american: "star.fill"
        case .modern: "waveform"
        }
    }
}

/// A round "portrait": initials on the era's colour.
struct StoryBadge: View {
    let story: MusicStory
    var size: CGFloat = 90
    var locked = false

    var body: some View {
        ZStack {
            Circle().fill(locked ? AnyShapeStyle(Color.gray.opacity(0.4)) : AnyShapeStyle(story.era.color.gradient))
            if locked {
                Image(systemName: "questionmark").font(.system(size: size * 0.42, weight: .black)).foregroundStyle(.white.opacity(0.8))
            } else {
                Text(story.initials)
                    .font(.system(size: size * 0.36, weight: .black, design: .serif))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: size * 0.04))
        .shadow(color: locked ? .clear : story.era.color.opacity(0.5), radius: 10, y: 4)
    }
}

/// Story time, inside a lesson: who made this music, and why it matters.
struct StoryCardView: View {
    let story: MusicStory
    let done: () -> Void
    @State private var shown = 1

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 12) {
                StoryBadge(story: story, size: 130)
                Label(story.era.name, systemImage: story.era.symbol)
                    .font(.headline)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .glassCapsule(tint: story.era.color)
                Text(story.era.years).font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                Text(story.name).font(.display(40)).lineLimit(2).minimumScaleFactor(0.7)
                Text(story.detail).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(story.facts.prefix(shown).enumerated()), id: \.offset) { _, fact in
                    Label(fact, systemImage: "sparkle")
                        .font(.title3)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Label("Listen for: \(story.listenFor)", systemImage: "ear")
                    .font(.headline)
                    .foregroundStyle(story.era.color)
                Spacer(minLength: 0)
                HStack {
                    if shown < story.facts.count {
                        Button("Another fact", systemImage: "plus.bubble.fill") {
                            withAnimation(.spring(duration: 0.4)) { shown += 1 }
                        }
                        .glassButton()
                    }
                    Spacer()
                    Button(action: done) {
                        Label("Let's play it", systemImage: "music.note").font(.display(26)).padding(.horizontal, 12)
                    }
                    .glassButton(prominent: true, tint: .green)
                    .controlSize(.extraLarge)
                    .voiceButton("Let's play it", action: done)
                }
            }
        }
        .padding(28)
        .frame(maxHeight: .infinity)
        .glassPanel(cornerRadius: 36, tint: story.era.color.opacity(0.15))
    }
}

/// On the finish screen: a new card for the Time Machine.
struct NewStoryBanner: View {
    let story: MusicStory

    var body: some View {
        HStack(spacing: 16) {
            StoryBadge(story: story, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text("New composer card!").font(.caption.weight(.heavy)).foregroundStyle(story.era.color)
                Text(story.name).font(.display(24))
                Text("\(story.era.name) · \(story.detail)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "clock.arrow.circlepath").font(.title).foregroundStyle(story.era.color)
        }
        .padding(14)
        .glassPanel(cornerRadius: 24, tint: story.era.color.opacity(0.25))
    }
}

/// The Time Machine: every card on a timeline, era by era.
struct TimeMachineView: View {
    let finished: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var open: MusicStory?

    private var collected: Set<String> { Set(MusicHistory.collected(finishedLessons: finished).map(\.id)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    Text("Every song you finish brings back a card from music history. Tap a card to read its story.")
                        .font(.title3).foregroundStyle(.secondary)
                    ForEach([Era.baroque, .classical, .romantic, .american, .folk]) { era in
                        let cards = MusicHistory.timeline.filter { $0.era == era }
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .firstTextBaseline) {
                                Label(era.name, systemImage: era.symbol).font(.display(30)).foregroundStyle(era.color)
                                Text(era.years).font(.headline).foregroundStyle(.secondary)
                                Spacer()
                                Text("\(cards.filter { collected.contains($0.id) }.count)/\(cards.count)")
                                    .font(.headline.monospacedDigit())
                            }
                            Text(era.blurb).font(.headline).foregroundStyle(.secondary)
                            ScrollView(.horizontal) {
                                HStack(spacing: 16) {
                                    ForEach(cards) { s in card(s) }
                                }
                                .padding(.vertical, 6)
                            }
                            .scrollIndicators(.hidden)
                        }
                        .padding(22)
                        .glassPanel(cornerRadius: 30, tint: era.color.opacity(0.12))
                    }
                }
                .padding(28)
            }
            .navigationTitle("Time Machine · \(collected.count)/\(MusicHistory.all.count) cards")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(item: $open) { s in StoryDetail(story: s) }
        }
    }

    private func card(_ s: MusicStory) -> some View {
        let got = collected.contains(s.id)
        let title = LessonLibrary.all.first { $0.id == s.lessonIDs.first }?.title ?? "a song"
        return Button {
            if got { open = s }
        } label: {
            VStack(spacing: 8) {
                StoryBadge(story: s, size: 80, locked: !got)
                Text(got ? s.name : "???").font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(got ? String(s.year) : "Play “\(title)”").font(.caption.bold()).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(width: 150, height: 190)
            .padding(10)
            .glassPanel(cornerRadius: 24, interactive: got)
        }
        .buttonStyle(.plain)
    }
}

private struct StoryDetail: View {
    let story: MusicStory
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 20) {
                    StoryBadge(story: story, size: 110)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(story.name).font(.display(38))
                        Text(story.detail).font(.title3).foregroundStyle(.secondary)
                        Label("\(story.era.name) · \(story.era.years)", systemImage: story.era.symbol)
                            .font(.headline).foregroundStyle(story.era.color)
                    }
                }
                ForEach(story.facts, id: \.self) { f in
                    Label(f, systemImage: "sparkle").font(.title3)
                }
                Label("Listen for: \(story.listenFor)", systemImage: "ear").font(.headline).foregroundStyle(story.era.color)
                Text("Music in the app").font(.headline).padding(.top, 8)
                ForEach(story.lessonIDs, id: \.self) { id in
                    if let l = LessonLibrary.all.first(where: { $0.id == id }) {
                        Label(l.title, systemImage: "music.note")
                    }
                }
            }
            .padding(32)
        }
        .presentationDetents([.large])
        .overlay(alignment: .topTrailing) {
            Button("Done") { dismiss() }.padding(20)
        }
    }
}
