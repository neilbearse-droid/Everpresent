import PianoLessons
import SwiftData
import SwiftUI

enum Route: Hashable {
    case lessons
    case learn(String)            // lesson id
    case play(String, Int)        // lesson id, tempo percent
    case findTheNote, freePlay, calibration, timingCheck, parent, earLab, fixtureRecorder
}

struct HomeView: View {
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var logs: [PracticeLog]
    @State private var path: [Route] = []
    @State private var editing: ProfileEditor.Target?

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 26) {
                Text("Piano Teacher")
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    // EarLab is a grown-up tool: long-press the title to open it.
                    .onLongPressGesture(minimumDuration: 1.2) { path.append(.earLab) }

                PlayerPicker(profiles: profiles, editing: $editing)

                if let current = profiles.first(where: { $0.profileID == player.currentID }) {
                    StreakBadge(profile: current, logs: logs)
                }

                if ear.calibration == nil {
                    Label("Set up the piano first so I can hear it properly.", systemImage: "exclamationmark.circle")
                        .font(.title3)
                        .foregroundStyle(.orange)
                }

                Grid(horizontalSpacing: 22, verticalSpacing: 22) {
                    GridRow {
                        HomeCard(title: "Lessons", subtitle: "Learn at your own pace, or play in time", symbol: "music.note.list", color: .green) {
                            path.append(.lessons)
                        }
                        HomeCard(title: "Find the Note", subtitle: "A note appears. Play it!", symbol: "music.note", color: .blue) {
                            path.append(.findTheNote)
                        }
                        HomeCard(title: "Free Play", subtitle: "Play anything. I'll name the notes", symbol: "sparkles", color: .orange) {
                            path.append(.freePlay)
                        }
                    }
                    GridRow {
                        HomeCard(title: "Set Up the Piano", subtitle: "Teach me what your piano sounds like", symbol: "slider.horizontal.3", color: .purple) {
                            path.append(.calibration)
                        }
                        HomeCard(title: "Timing Check", subtitle: "Play along so Play mode judges fairly", symbol: "metronome", color: .teal) {
                            path.append(.timingCheck)
                        }
                        GrownUpsCard { path.append(.parent) }
                    }
                }
                .frame(maxHeight: 420)
            }
            .padding(36)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .lessons: LessonListView(path: $path)
                case .learn(let id):
                    if let lesson = LessonLibrary.all.first(where: { $0.id == id }) {
                        LearnView(lesson: lesson) { nextID in
                            // Swap this lesson for the next one in the stack.
                            path.removeLast()
                            path.append(.learn(nextID))
                        }
                        .id(id)
                    } else {
                        ContentUnavailableView("Lesson not found", systemImage: "questionmark.folder")
                    }
                case .play(let id, let tempo):
                    if let lesson = LessonLibrary.all.first(where: { $0.id == id }) {
                        PlayView(lesson: lesson, tempoPercent: tempo).id("\(id)-\(tempo)")
                    } else {
                        ContentUnavailableView("Lesson not found", systemImage: "questionmark.folder")
                    }
                case .findTheNote: FindTheNoteView()
                case .freePlay: FreePlayView()
                case .calibration: CalibrationView()
                case .timingCheck: TimingCheckView()
                case .parent: ParentView()
                case .earLab: EarLabView(path: $path)
                case .fixtureRecorder: FixtureRecorderView()
                }
            }
            .sheet(item: $editing) { target in ProfileEditor(target: target) }
        }
        .task {
            if ear.calibration == nil { ear.apply(PianoSetup.latest(in: modelContext)) }
            #if DEBUG
            openSmokeRoute()
            #endif
        }
        .onChange(of: profiles.map(\.profileID), initial: true) { _, ids in
            // Keep a valid player selected.
            if player.currentID == nil || !ids.contains(player.currentID!) { player.currentID = ids.first }
        }
    }
}

#if DEBUG
extension HomeView {
    /// CI smoke test: `-smokeRoute learn:01-middle-c` (a launch argument,
    /// read through UserDefaults) opens that screen straight away, with a
    /// sample player, so a simulator run can check it draws without crashing.
    fileprivate func openSmokeRoute() {
        guard let spec = UserDefaults.standard.string(forKey: "smokeRoute") else { return }
        if profiles.isEmpty {
            let p = Profile(name: "Sam", color: .teal)
            modelContext.insert(p)
            modelContext.insert(PracticeLog(profileID: p.profileID, date: Date().addingTimeInterval(-86_400), seconds: 600, activity: "learn"))
            modelContext.insert(PracticeLog(profileID: p.profileID, date: Date(), seconds: 300, activity: "play"))
            try? modelContext.save()
            player.currentID = p.profileID
        }
        let parts = spec.split(separator: ":").map(String.init)
        let route: Route? = switch parts.first {
        case "lessons": .lessons
        case "learn" where parts.count > 1: .learn(parts[1])
        case "play" where parts.count > 1: .play(parts[1], parts.count > 2 ? Int(parts[2]) ?? 100 : 100)
        case "findTheNote": .findTheNote
        case "freePlay": .freePlay
        case "calibration": .calibration
        case "timingCheck": .timingCheck
        case "parent": .parent
        case "earLab": .earLab
        default: nil
        }
        if let route { path = [route] }
    }
}
#endif

/// "Who's playing?" One big chip per kid, plus one to add a player.
private struct PlayerPicker: View {
    let profiles: [Profile]
    @Binding var editing: ProfileEditor.Target?
    @Environment(PlayerState.self) private var player

    var body: some View {
        HStack(spacing: 14) {
            Text(profiles.isEmpty ? "Who's playing? Add your name:" : "Who's playing?")
                .font(.title2.bold())
                .foregroundStyle(.secondary)
            ForEach(profiles) { p in
                let selected = p.profileID == player.currentID
                Button { player.currentID = p.profileID } label: {
                    Text(p.name)
                        .font(.title2.bold())
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .foregroundStyle(selected ? .white : p.color)
                        .background(Capsule().fill(selected ? p.color : p.color.opacity(0.15)))
                }
                .buttonStyle(.plain)
            }
            if profiles.count < 6 {
                Button { editing = .new } label: {
                    Label("Add", systemImage: "plus").font(.title3.bold())
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

/// Days in a row and minutes today for the current player.
private struct StreakBadge: View {
    let profile: Profile
    let logs: [PracticeLog]

    var body: some View {
        let mine = logs.filter { $0.profileID == profile.profileID }.map { (date: $0.date, seconds: $0.seconds) }
        let byDay = PracticeStats.secondsByDay(mine)
        let streak = PracticeStats.streak(byDay)
        let today = (byDay[Calendar.current.startOfDay(for: Date())] ?? 0) / 60
        HStack(spacing: 22) {
            Label(streak == 1 ? "1 day in a row" : "\(streak) days in a row", systemImage: "flame.fill")
                .foregroundStyle(streak > 0 ? .orange : .secondary)
            Label("\(Int(today.rounded())) min today", systemImage: "clock")
                .foregroundStyle(.secondary)
        }
        .font(.title3.bold())
    }
}

private struct HomeCard: View {
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 42))
                Text(title).font(.title2.bold())
                Text(subtitle).font(.headline).multilineTextAlignment(.center).opacity(0.85)
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 26))
        }
        .buttonStyle(.plain)
    }
}

/// The parent screen opens on a one-second press, so a tap from a small
/// sibling does not wander in.
private struct GrownUpsCard: View {
    let open: () -> Void
    @State private var hint = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2.fill").font(.system(size: 42))
            Text("Grown-ups").font(.title2.bold())
            Text(hint ? "Keep holding…" : "Press and hold to open").font(.headline).opacity(0.85)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.gray.gradient, in: RoundedRectangle(cornerRadius: 26))
        .onLongPressGesture(minimumDuration: 1.0, perform: open) { pressing in hint = pressing }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
    }
}

/// Shown on listening screens when the microphone is not available.
struct MicStatusBanner: View {
    @Environment(EarSession.self) private var ear

    var body: some View {
        switch ear.status {
        case .needsPermission:
            Label("Piano Teacher needs the microphone. Turn it on in Settings > Privacy > Microphone.", systemImage: "mic.slash")
                .foregroundStyle(.red)
        case .failed(let message):
            Label("The microphone did not start: \(message)", systemImage: "mic.slash")
                .foregroundStyle(.red)
        case .stopped, .running:
            EmptyView()
        }
    }
}
