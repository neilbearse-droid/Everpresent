import Charts
import PianoLessons
import SwiftData
import SwiftUI

/// For grown-ups: each kid's practice over the last four weeks, their
/// lesson progress, and the switches (unlock all, helpers, players).
struct ParentView: View {
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var logs: [PracticeLog]
    @Query(sort: \LessonResult.playedAt, order: .reverse) private var results: [LessonResult]
    @AppStorage("unlockAllLessons") private var unlockAll = false
    @AppStorage("showHelpers") private var showHelpers = true
    @AppStorage("latencyOffset") private var latency = 0.03
    @State private var editing: ProfileEditor.Target?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if profiles.isEmpty {
                    ContentUnavailableView("No players yet", systemImage: "person.2",
                                           description: Text("Add the kids on the home screen (\"Who's playing?\")."))
                }
                ForEach(profiles) { p in
                    KidReport(profile: p,
                              logs: logs.filter { $0.profileID == p.profileID },
                              results: results.filter { $0.profileID == p.profileID },
                              edit: { editing = .edit(p) })
                }

                GroupBox("Settings") {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Unlock all lessons", isOn: $unlockAll)
                        Toggle("Show note names and keyboard (helpers)", isOn: $showHelpers)
                        LabeledContent("Play-mode timing offset", value: "\(Int((latency * 1000).rounded())) ms")
                        Text("Run Timing Check from the home screen to measure it on this piano.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
                .font(.title3)
            }
            .padding(28)
        }
        .navigationTitle("Grown-ups")
        .sheet(item: $editing) { target in ProfileEditor(target: target) }
    }
}

private struct KidReport: View {
    let profile: Profile
    let logs: [PracticeLog]
    let results: [LessonResult]
    let edit: () -> Void

    var body: some View {
        let byDay = PracticeStats.secondsByDay(logs.map { (date: $0.date, seconds: $0.seconds) })
        let days = PracticeStats.recentMinutes(byDay, days: 28)
        let lastWeek = days.suffix(7).reduce(0) { $0 + $1.minutes }
        let fourWeeks = days.reduce(0) { $0 + $1.minutes }
        let lessons = LessonLibrary.all
        let learnBest = LessonProgress.byLesson(results.filter { !$0.isPlay })
        let playBest = LessonProgress.byLesson(results.filter(\.isPlay))
        let finished = lessons.filter { (learnBest[$0.id]?.bestStars ?? 0) > 0 }.count

        GroupBox {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 30) {
                    stat("\(PracticeStats.streak(byDay))", "days in a row")
                    stat("\(Int(lastWeek.rounded()))", "minutes this week")
                    stat("\(Int(fourWeeks.rounded()))", "minutes in 4 weeks")
                    stat("\(finished) / \(lessons.count)", "lessons finished")
                    stat("\(learnBest.values.reduce(0) { $0 + $1.bestStars } + playBest.values.reduce(0) { $0 + $1.bestStars })", "stars")
                }

                Chart(days, id: \.day) { d in
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Minutes", d.minutes))
                        .foregroundStyle(profile.color.gradient)
                }
                .chartYAxisLabel("Minutes")
                .frame(height: 180)

                if let recent = results.first {
                    let title = lessons.first { $0.id == recent.lessonID }?.title ?? recent.lessonID
                    Text("Last played: \(title) (\(recent.isPlay ? "Play \(recent.tempoPercent ?? 100)%" : "Learn")), \(recent.stars) stars, \(recent.playedAt.formatted(.relative(presentation: .named)))")
                        .font(.headline).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Circle().fill(profile.color).frame(width: 18, height: 18)
                Text(profile.name).font(.title.bold())
                Spacer()
                Button("Edit", systemImage: "pencil", action: edit)
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading) {
            Text(value).font(.system(size: 30, weight: .heavy, design: .rounded)).foregroundStyle(profile.color)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
