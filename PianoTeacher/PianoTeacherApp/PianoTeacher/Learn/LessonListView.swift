import PianoLessons
import SwiftData
import SwiftUI

/// The lesson path: cards in curriculum order, for the current player. A
/// lesson unlocks when the one before it has any stars (Learn or Play). A
/// parent can unlock everything from the toolbar menu or the Grown-ups screen.
///
/// The switch at the top picks the mode: Learn waits for each note; Play
/// scrolls in time at 50, 75 or 100% speed.
struct LessonListView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case learn = "Learn", play = "Play"
        var id: String { rawValue }
    }

    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query private var results: [LessonResult]
    @AppStorage("unlockAllLessons") private var unlockAll = false
    @AppStorage("lessonMode") private var mode: Mode = .learn
    @AppStorage("playTempo") private var tempo = 75

    private let lessons = LessonLibrary.all

    var body: some View {
        let mine = results.filter { player.owns($0.profileID) }
        let any = LessonProgress.byLesson(mine)
        let progress = LessonProgress.byLesson(mine.filter { mode == .play ? $0.isPlay : !$0.isPlay })
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 18) {
                    Picker("Mode", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                    .padding(8).glassCapsule()
                    if mode == .play {
                        Picker("Speed", selection: $tempo) {
                            Text("Slow 50%").tag(50)
                            Text("Medium 75%").tag(75)
                            Text("Full 100%").tag(100)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 420)
                        .padding(8).glassCapsule()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    Spacer()
                }
                Text(mode == .learn ? "The music waits for you at every note." : "The notes scroll to the line. Play each one as it gets there!")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 22)], spacing: 22) {
                    ForEach(Array(lessons.enumerated()), id: \.element.id) { index, lesson in
                        let prev = lessons[max(0, index - 1)].id
                        let unlocked = unlockAll || index == 0 || (any[prev]?.bestStars ?? 0) > 0
                            || player.skipped.contains(prev) || player.skipped.contains(lesson.id)
                        LessonCard(number: index + 1, lesson: lesson, progress: progress[lesson.id], unlocked: unlocked) {
                            path.append(mode == .learn ? .learn(lesson.id) : .play(lesson.id, tempo))
                        }
                    }
                }
            }
            .padding(24)
            .animation(.smooth, value: mode)
        }
        .screenBackground(player.tint)
        .navigationTitle("Lessons")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle("Unlock all lessons", isOn: $unlockAll)
                } label: {
                    Label("Parent", systemImage: "person.badge.key")
                }
            }
        }
        .overlay {
            if lessons.isEmpty {
                ContentUnavailableView("No lessons found", systemImage: "music.note.list",
                                       description: Text("The lesson files are missing from the app."))
            }
        }
    }
}

private struct LessonCard: View {
    let number: Int
    let lesson: Lesson
    let progress: LessonProgress?
    let unlocked: Bool
    let action: () -> Void

    private var handColour: Color {
        switch lesson.hands {
        case .left: .purple
        case .right: .blue
        case .both: .teal
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(number)")
                        .font(.display(22))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(unlocked ? handColour.gradient : Color.gray.gradient))
                        .shadow(color: unlocked ? handColour.opacity(0.45) : .clear, radius: 8, y: 3)
                    Spacer()
                    if unlocked {
                        StarsView(count: progress?.bestStars ?? 0, size: 22)
                    } else {
                        Image(systemName: "lock.fill").font(.title2).foregroundStyle(.secondary)
                    }
                }
                Text(lesson.title).font(.display(24, weight: .bold))
                Text(lesson.summary).font(.headline).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                HStack(spacing: 14) {
                    Label(lesson.hands == .left ? "Left hand" : (lesson.hands == .both ? "Both hands" : "Right hand"),
                          systemImage: lesson.hands == .left ? "hand.raised" : "hand.raised.fill")
                    if let best = progress?.bestAccuracy, (progress?.plays ?? 0) > 0 {
                        Label("Best \(Int((best * 100).rounded()))%", systemImage: "target")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(cornerRadius: 30, tint: unlocked && (progress?.bestStars ?? 0) == 3 ? .yellow.opacity(0.25) : nil, interactive: unlocked)
            .opacity(unlocked ? 1 : 0.55)
        }
        .buttonStyle(PressScale())
        .disabled(!unlocked)
    }
}

/// Zero to three stars.
struct StarsView: View {
    let count: Int
    var size: CGFloat = 28
    /// Pop the earned stars in one after another (finish screens).
    var animated = false
    @State private var shown = 0

    var body: some View {
        HStack(spacing: size * 0.15) {
            ForEach(0..<3, id: \.self) { i in
                let lit = i < (animated ? shown : count)
                Image(systemName: lit ? "star.fill" : "star")
                    .foregroundStyle(lit ? AnyShapeStyle(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.gray.opacity(0.45)))
                    .shadow(color: lit ? .orange.opacity(0.5) : .clear, radius: size * 0.2)
                    .scaleEffect(animated && lit ? 1 : (animated ? 0.8 : 1))
                    .symbolEffect(.bounce, value: lit)
            }
        }
        .font(.system(size: size))
        .accessibilityLabel("\(count) of 3 stars")
        .task {
            guard animated else { return }
            for i in 1...max(1, count) where i <= count {
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.spring(duration: 0.4, bounce: 0.5)) { shown = i }
            }
        }
    }
}
