import PianoLessons
import SwiftData
import SwiftUI

/// The lesson path: cards in curriculum order. A lesson unlocks when the one
/// before it has been finished (any stars). A parent can unlock everything
/// from the toolbar menu.
struct LessonListView: View {
    @Binding var path: [Route]
    @Query private var results: [LessonResult]
    @AppStorage("unlockAllLessons") private var unlockAll = false

    private let lessons = LessonLibrary.all

    var body: some View {
        let progress = LessonProgress.byLesson(results)
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 20) {
                ForEach(Array(lessons.enumerated()), id: \.element.id) { index, lesson in
                    let unlocked = unlockAll || index == 0 || (progress[lessons[index - 1].id]?.bestStars ?? 0) > 0
                    LessonCard(number: index + 1, lesson: lesson, progress: progress[lesson.id], unlocked: unlocked) {
                        path.append(.learn(lesson.id))
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("Learn")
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

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(number)")
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(unlocked ? Color.accentColor.opacity(0.15) : Color.gray.opacity(0.15)))
                    Spacer()
                    if unlocked {
                        StarsView(count: progress?.bestStars ?? 0, size: 22)
                    } else {
                        Image(systemName: "lock.fill").font(.title2).foregroundStyle(.secondary)
                    }
                }
                Text(lesson.title).font(.title2.bold())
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
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(uiColor: .secondarySystemBackground)))
            .opacity(unlocked ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!unlocked)
    }
}

/// Zero to three stars.
struct StarsView: View {
    let count: Int
    var size: CGFloat = 28

    var body: some View {
        HStack(spacing: size * 0.15) {
            ForEach(0..<3, id: \.self) { i in
                Image(systemName: i < count ? "star.fill" : "star")
                    .foregroundStyle(i < count ? Color.yellow : Color.gray.opacity(0.5))
            }
        }
        .font(.system(size: size))
        .accessibilityLabel("\(count) of 3 stars")
    }
}
