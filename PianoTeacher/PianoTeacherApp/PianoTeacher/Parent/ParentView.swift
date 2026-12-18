import Charts
import PianoLessons
import SwiftData
import SwiftUI

/// For grown-ups: each kid's practice over the last four weeks, their
/// lesson progress, and the switches (unlock all, helpers, players).
struct ParentView: View {
    @Environment(VoiceCommands.self) private var voice
    @Environment(PlayerState.self) private var player
    @Environment(EarSession.self) private var ear
    @AppStorage(Reminders.enabledKey) private var remindersOn = false
    @AppStorage(Reminders.hourKey) private var reminderHour = 16
    @AppStorage(Reminders.minuteKey) private var reminderMinute = 30
    @State private var pairingKeyboard = false
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var logs: [PracticeLog]
    @Query(sort: \LessonResult.playedAt, order: .reverse) private var results: [LessonResult]
    @AppStorage("unlockAllLessons") private var unlockAll = false
    @AppStorage("showHelpers") private var showHelpers = true
    @AppStorage("victoryChimes") private var chimes = true
    @AppStorage("dailyXPGoal") private var dailyGoal = XP.dailyGoal
    @AppStorage("latencyOffset") private var latency = 0.03
    @State private var editing: ProfileEditor.Target?
    @State private var claudeKey = ""
    @State private var hasClaudeKey = APIKeyStore.hasKey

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

                HStack(spacing: 14) {
                    NavigationLink(value: Route.teacherReport) {
                        Label("Report for the teacher", systemImage: "doc.text.fill").font(.title3.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: true, tint: .indigo)
                    NavigationLink(value: Route.concert) {
                        Label("Family Concert", systemImage: "music.mic").font(.title3.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: true, tint: .purple)
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text("Settings").font(.display(28, weight: .bold))
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Unlock all lessons", isOn: $unlockAll)
                        LabeledContent("Starting point (\(player.name ?? "this player"))",
                                       value: player.placement?.unit?.title ?? "Not set yet")
                        Button("Redo the skills check for \(player.name ?? "this player")", systemImage: "scope") {
                            player.requestPlacement()
                        }
                        Text(player.placementRequested
                             ? "Done: go back to the home screen and tap “Find your starting point”. Stars already earned are kept."
                             : "Clears the starting point, and the home screen offers the skills check again. Stars already earned are kept.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Toggle("Show note names and keyboard (helpers)", isOn: $showHelpers)
                        Toggle("Victory chimes", isOn: $chimes)
                        Toggle("Voice buttons (say \u{201C}Let\u{2019}s go\u{201D} to press)", isOn: Bindable(voice).enabled)
                        Divider()
                        Text("Practice reminders").font(.headline)
                        Toggle("A daily nudge from \(player.buddy.name)", isOn: $remindersOn)
                            .onChange(of: remindersOn) { _, on in
                                Task {
                                    if on, !(await Reminders.requestPermission()) { remindersOn = false }
                                    Reminders.refresh(buddy: player.buddy, name: player.name, goal: nil, practisedToday: false)
                                }
                            }
                        if remindersOn {
                            DatePicker("Time", selection: Binding(
                                get: { Calendar.current.date(from: DateComponents(hour: reminderHour, minute: reminderMinute)) ?? Date() },
                                set: { d in
                                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                                    reminderHour = c.hour ?? 16; reminderMinute = c.minute ?? 30
                                    Reminders.refresh(buddy: player.buddy, name: player.name, goal: nil, practisedToday: false)
                                }), displayedComponents: .hourAndMinute)
                            Text("Skipped on days they've already practised. It counts down to a recital or concert when one is planned.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Divider()
                        Text("Digital piano").font(.headline)
                        LabeledContent("Keyboard", value: ear.keyboardName ?? "None connected")
                        Button("Pair a Bluetooth MIDI keyboard", systemImage: "dot.radiowaves.left.and.right") { pairingKeyboard = true }
                        Text("Plug a digital piano in with a USB cable (USB-C, or Apple's camera adapter), or pair it over Bluetooth. The app then reads the keys directly: every note heard perfectly, and how hard each key was pressed.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Divider()
                        Stepper("Daily goal: \(dailyGoal) XP", value: $dailyGoal, in: 20...150, step: 10)
                        LabeledContent("Play-mode timing offset", value: "\(Int((latency * 1000).rounded())) ms")
                        Text("Run Timing Check from the home screen to measure it on this piano.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Divider()
                        Text("Reading sheet music with Claude").font(.headline)
                        Text("Scan music reads printed pages on this iPad. For hard pages, \u{201C}Ask Claude to read it\u{201D} sends the photos to Anthropic over the internet. It uses your own API key from console.anthropic.com and costs a few cents a page. Nothing else in the app goes online.")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            SecureField(hasClaudeKey ? "Key saved (paste a new one to replace it)" : "Paste an API key (sk-ant-…)", text: $claudeKey)
                                .textFieldStyle(.roundedBorder)
                            Button("Save") { APIKeyStore.save(claudeKey); claudeKey = ""; hasClaudeKey = APIKeyStore.hasKey }
                                .disabled(claudeKey.trimmingCharacters(in: .whitespaces).count < 20)
                            if hasClaudeKey {
                                Button("Remove", role: .destructive) { APIKeyStore.save(""); hasClaudeKey = false }
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.title3)
                .padding(26)
                .glassPanel(cornerRadius: 32)
            }
            .padding(28)
        }
        .screenBackground(.indigo)
        .navigationTitle("Grown-ups")
        .sheet(item: $editing) { target in ProfileEditor(target: target) }
        .sheet(isPresented: $pairingKeyboard) { BluetoothMIDIPicker().ignoresSafeArea() }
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

        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Circle().fill(profile.color.gradient).frame(width: 34, height: 34)
                    .overlay(Text(String(profile.name.prefix(1))).font(.headline).foregroundStyle(.white))
                Text(profile.name).font(.display(32))
                Spacer()
                Button("Edit", systemImage: "pencil", action: edit).glassButton()
            }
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
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .chartYAxisLabel("Minutes")
                .frame(height: 180)

                if let recent = results.first {
                    let title = lessons.first { $0.id == recent.lessonID }?.title ?? recent.lessonID
                    Text("Last played: \(title) (\(recent.isPlay ? "Play \(recent.tempoPercent ?? 100)%" : "Learn")), \(recent.stars) stars, \(recent.playedAt.formatted(.relative(presentation: .named)))")
                        .font(.headline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(26)
        .glassPanel(cornerRadius: 34, tint: profile.color.opacity(0.18))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading) {
            Text(value).font(.display(32)).foregroundStyle(profile.color.gradient)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
