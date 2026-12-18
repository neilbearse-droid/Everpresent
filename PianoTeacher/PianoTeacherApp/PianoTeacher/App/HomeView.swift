import PianoLessons
import SwiftData
import SwiftUI

enum Route: Hashable {
    case lessons
    case learn(String)            // lesson id
    case play(String, Int)        // lesson id, tempo percent
    case teach(String)            // lesson id, with Pip
    case findTheNote, freePlay, calibration, timingCheck, parent, earLab, fixtureRecorder, path
    case arcade, noteRush, pipSays, songBook
    /// Skills check: where a new player should start.
    case placement
    case chartPractice(ChartSpec), jam(ChartSpec)
    /// The teacher's studio, and its ear-and-theory drills.
    case studio
    case drill(String)
    /// Recital Prep, a mock recital (lesson id, tempo), calm breathing, and
    /// pieces imported from a teacher.
    case recital, myPieces, breathe
    case perform(String, Int)
    /// Fix-it Missions: the bug list, and one mission (its id).
    case bugs
    case fixIt(String)
    /// Piano Partners (duets).
    case partners
    /// Ear Detective (play by ear).
    case detective
    /// Then & Now recordings.
    case thenAndNow
    /// Melody Maker (compose).
    case melodyMaker
    /// Scan sheet music from photos.
    case scanMusic
    /// Loud & Soft, the theory workbook, the report for the real teacher,
    /// and Family Concert Night.
    case dynamics, theory, teacherReport, concert
    /// Pattern Coach: mistake patterns and drills made for them.
    case coach
    /// Everything that isn't on the home screen, grouped.
    case explore
    /// Holiday Carols (shown on home in December).
    case carols
    /// Note Sketch: write notes with the Apple Pencil.
    case noteSketch
    /// The very first time at the piano (FirstSongView).
    case firstSong
}

struct HomeView: View {
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var logs: [PracticeLog]
    @Query private var results: [LessonResult]
    @State private var path: [Route] = []
    @State private var editing: ProfileEditor.Target?

    /// A player who hasn't chosen a starting point or played anything yet.
    /// A brand-new player: nothing on the home screen but their first song.
    private var needsFirstSong: Bool {
        guard let id = player.currentID else { return false }
        return player.placement == nil && !player.placementRequested && !FirstSong.isDone(for: id)
            && !results.contains(where: { $0.profileID == id })
    }

    private var needsPlacement: Bool {
        player.placement == nil && player.currentID != nil
            && (player.placementRequested || !results.contains(where: { $0.profileID == player.currentID }))
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 4) {
                    Text("Piano Teacher")
                        .font(.display(52))
                        .foregroundStyle(LinearGradient(colors: [.primary, player.tint], startPoint: .leading, endPoint: .trailing))
                        // EarLab is a grown-up tool: long-press the title to open it.
                        .onLongPressGesture(minimumDuration: 1.2) { path.append(.earLab) }
                    Text(greeting)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                    // The current player's streak sits under the greeting, so
                    // the row below has room for everyone's names.
                    if let current = profiles.first(where: { $0.profileID == player.currentID }) {
                        StreakBadge(profile: current, logs: logs)
                            .padding(.top, 6)
                    }
                }

                // Players, plus the grown-up corner, all in one row at the top.
                HStack(spacing: 16) {
                    // Names never squeeze: with many players the row scrolls.
                    ScrollView(.horizontal) {
                        GlassGroup(spacing: 12) {
                            PlayerPicker(profiles: profiles, editing: $editing)
                                .padding(.vertical, 6).padding(.horizontal, 4)
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    Spacer(minLength: 0)
                    Button("Set up piano", systemImage: "slider.horizontal.3") { path.append(.calibration) }
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .glassButton()
                        .fixedSize()
                    GrownUpsButton { path.append(.parent) }
                        .fixedSize()
                }

                if profiles.isEmpty {
                    WelcomeHero { editing = .new }
                } else if needsFirstSong {
                    FirstSongHero(name: player.name ?? "friend") { path.append(.firstSong) }
                    Button("Already play a bit? Take the skills check instead") { path.append(.placement) }
                        .font(.headline).foregroundStyle(.secondary)
                } else {
                // One first step at a time: set up the piano, then find a starting point.
                if ear.calibration == nil {
                    Button { path.append(.calibration) } label: {
                        Label("Set up the piano first so I can hear it properly", systemImage: "exclamationmark.circle.fill")
                            .font(.headline)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .glassCapsule(tint: .orange, interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                if ear.calibration != nil, needsPlacement {
                    Button { path.append(.placement) } label: {
                        HStack(spacing: 14) {
                            Text("🎯").font(.system(size: 34))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("New here? Find your starting point").font(.title2.bold())
                                Text("Brand new, or already playing? A 3-minute skills check puts you in the right place.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.title3.bold()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 22).padding(.vertical, 16)
                        .glassPanel(cornerRadius: 26, tint: .blue.opacity(0.25), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .voiceButton("Find my starting point") { path.append(.placement) }
                }

                if !needsPlacement {
                    ContinueHero(results: results) { route in path.append(route) }
                }

                if Carols.inSeason(Date()) {
                    Button { path.append(.carols) } label: {
                        HStack(spacing: 14) {
                            Text("🎄").font(.system(size: 34))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Holiday Carols").font(.title2.bold())
                                Text("\(Carols.all.count) carols to learn, from Jingle Bells to Silent Night")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.title3.bold()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 24).padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .glassPanel(cornerRadius: 26, tint: .red.opacity(0.35), interactive: true)
                    }
                    .buttonStyle(PressScale())
                }

                // Three big choices. Everything else lives in Explore.
                GlassGroup(spacing: 24) {
                    HStack(spacing: 22) {
                        HomeCard(title: "Lessons", subtitle: "Your path, one step at a time", symbol: "map.fill", color: .green) {
                            path.append(.path)
                        }
                        HomeCard(title: "Arcade", subtitle: "Games on the real piano", symbol: "gamecontroller.fill", color: .pink) {
                            path.append(.arcade)
                        }
                        HomeCard(title: "Explore", subtitle: "Songs, recitals, theory and more", symbol: "square.grid.2x2.fill", color: .indigo) {
                            path.append(.explore)
                        }
                    }
                }
                .frame(height: 230)
                }
            }
            .padding(.horizontal, 36).padding(.vertical, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .screenBackground(player.tint)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .lessons: LessonListView(path: $path)
                case .learn(let id):
                    if let lesson = LessonLibrary.lesson(id) {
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
                    if let lesson = LessonLibrary.lesson(id) {
                        PlayView(lesson: lesson, tempoPercent: tempo).id("\(id)-\(tempo)")
                    } else {
                        ContentUnavailableView("Lesson not found", systemImage: "questionmark.folder")
                    }
                case .teach(let id):
                    if let lesson = LessonLibrary.lesson(id) {
                        TeacherView(lesson: lesson) { nextID in
                            path.removeLast()
                            path.append(.teach(nextID))
                        }
                        .id(id)
                    } else {
                        ContentUnavailableView("Lesson not found", systemImage: "questionmark.folder")
                    }
                case .path: PathView(path: $path)
                case .studio: StudioView(path: $path)
                case .recital: RecitalView(path: $path)
                case .myPieces: MyPiecesView(path: $path)
                case .breathe: BreatheView()
                case .bugs: BugsView(path: $path)
                case .detective: DetectiveView(path: $path)
                case .thenAndNow: ThenAndNowView(path: $path)
                case .melodyMaker: MelodyMakerView(path: $path)
                case .scanMusic: ScanMusicView(path: $path)
                case .dynamics: DynamicsView(path: $path)
                case .theory: TheoryView(path: $path)
                case .teacherReport: TeacherReportView(path: $path)
                case .concert: ConcertView(path: $path)
                case .coach: PatternCoachView(path: $path)
                case .explore: ExploreView(path: $path)
                case .carols: CarolsView(path: $path)
                case .noteSketch: NoteSketchView()
                case .firstSong: FirstSongView(path: $path)
                case .placement: PlacementView(path: $path)
                case .partners: PartnersView(path: $path)
                case .fixIt(let id):
                    if let mission = FixIt.missionLesson(id) {
                        FixItView(mission: mission, path: $path).id(id)
                    } else {
                        ContentUnavailableView("Mission not found", systemImage: "ladybug")
                    }
                case .perform(let id, let tempo):
                    if let lesson = LessonLibrary.lesson(id) {
                        PlayView(lesson: lesson, tempoPercent: tempo, performance: true).id("perform-\(id)-\(tempo)")
                    } else {
                        ContentUnavailableView("Piece not found", systemImage: "questionmark.folder")
                    }
                case .drill(let id):
                    if let d = StudioDrill.make(id: id) {
                        TeacherView(lesson: d.lesson, challenges: d.challenges).id(id)
                    } else {
                        ContentUnavailableView("Drill not found", systemImage: "questionmark.folder")
                    }
                case .findTheNote: FindTheNoteView()
                case .freePlay: FreePlayView()
                case .calibration: CalibrationView()
                case .timingCheck: TimingCheckView()
                case .parent: ParentView()
                case .earLab: EarLabView(path: $path)
                case .fixtureRecorder: FixtureRecorderView()
                case .arcade: ArcadeView(path: $path)
                case .noteRush: NoteRushView()
                case .pipSays: PipSaysView()
                case .songBook: SongBookView(path: $path)
                case .chartPractice(let spec): ChartPracticeView(spec: spec).id(spec)
                case .jam(let spec): JamView(spec: spec).id(spec)
                }
            }
            .sheet(item: $editing) { target in ProfileEditor(target: target).presentationSizing(.page) }
            .onChange(of: player.startFirstSong) {
                guard player.startFirstSong else { return }
                player.startFirstSong = false
                Task {
                    // Let the sheet slide away first.
                    try? await Task.sleep(for: .milliseconds(600))
                    if needsFirstSong { path.append(.firstSong) }
                }
            }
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
            adoptUnownedHistory(to: ids.first)
            syncPlayer()
        }
        .onChange(of: player.currentID) { syncPlayer() }
        .onChange(of: profiles.map(\.colorName)) { syncPlayer() }
        .onChange(of: profiles.map(\.buddyID)) { syncPlayer() }
        .animation(.smooth(duration: 0.6), value: player.currentID)
    }
}

extension HomeView {
    /// Practice saved before anyone added a profile has no owner, and would
    /// otherwise count for every kid (XP, badges, unlocks). Once the first
    /// profile exists, it becomes theirs.
    func adoptUnownedHistory(to owner: UUID?) {
        guard let owner else { return }
        var changed = false
        for r in results where r.profileID == nil { r.profileID = owner; changed = true }
        for l in logs where l.profileID == nil { l.profileID = owner; changed = true }
        if changed { try? modelContext.save() }
    }

    /// The Recital Prep card: the countdown, if there's a recital coming.
    fileprivate var recitalSubtitle: String {
        guard let plan = RecitalStore.load(player.currentID) else { return "A performance coming up? Let's get you ready" }
        switch Recital.daysLeft(plan, now: Date()) {
        case ..<0: return "How did it go? Tell \(player.buddy.name)!"
        case 0: return "Today's the day! ⭐️"
        case 1: return "Tomorrow! One easy run today"
        case let d: return "\(d) days to \(plan.event)"
        }
    }

    fileprivate var greeting: String {
        if let name = player.name { return "Hi, \(name)! Ready to play?" }
        return "Your piano, your pace."
    }

    fileprivate func syncPlayer() {
        let current = profiles.first { $0.profileID == player.currentID }
        player.tint = current?.color ?? .blue
        player.name = current?.name
        player.buddy = current?.buddy ?? .pip
    }
}

#if DEBUG
extension HomeView {
    /// CI smoke test: `-smokeRoute learn:01-middle-c` (a launch argument,
    /// read through UserDefaults) opens that screen straight away, with a
    /// sample player, so a simulator run can check it draws without crashing.
    fileprivate func openSmokeRoute() {
        guard var spec = UserDefaults.standard.string(forKey: "smokeRoute") else { return }
        // "teach:01-middle-c@roo" draws that screen with Roo as the teacher.
        var buddy: Buddy?
        if let at = spec.firstIndex(of: "@") {
            buddy = Buddy(rawValue: String(spec[spec.index(after: at)...]))
            spec = String(spec[..<at])
        }
        var me = profiles.first { $0.profileID == player.currentID } ?? profiles.first
        if profiles.isEmpty {
            let p = Profile(name: "Sam", color: .teal)
            me = p
            modelContext.insert(p)
            modelContext.insert(PracticeLog(profileID: p.profileID, date: Date().addingTimeInterval(-86_400), seconds: 600, activity: "learn"))
            modelContext.insert(PracticeLog(profileID: p.profileID, date: Date(), seconds: 300, activity: "play"))
            try? modelContext.save()
            player.currentID = p.profileID
        }
        if let buddy, let me {
            me.buddyID = buddy.rawValue
            try? modelContext.save()
            player.buddy = buddy
        }
        if spec == "newPlayer" {
            editing = .new
            return
        }
        if spec == "homeFamily" {
            // Three kids with longer names: the name row must stay readable.
            for (name, colour) in [("Alexandra", ProfileColor.orange), ("Benjamin", .green), ("Charlotte", .purple)] {
                modelContext.insert(Profile(name: name, color: colour))
            }
            try? modelContext.save()
        }
        if (spec == "arcade" || spec == "partners") && profiles.count < 2 {
            // A sibling with scores, so the leaderboard shows.
            let p = Profile(name: "Alex", color: .orange)
            modelContext.insert(p)
            for (game, score) in [(ArcadeGame.noteRush, 340), (ArcadeGame.pipSays, 6)] {
                let r = LessonResult(lessonID: game.rawValue, playedAt: Date(), stars: game.medal(for: score),
                                     accuracy: 0.9, wrongAttempts: 0, seconds: 60, profileID: p.profileID,
                                     mode: "arcade", xp: game.xp(for: score))
                r.score = score
                modelContext.insert(r)
            }
            try? modelContext.save()
        }
        if spec == "scanFix" { ScanMusicView.smokeSample = true }
        if spec == "firstSongWalk" { FirstSongView.smokeStage = .walk }
        if spec == "firstSongDone" { FirstSongView.smokeStage = .playback }
        if spec == "recital" || spec == "myPieces" || spec == "recitalSetup" {
            // A sample imported piece (a course song under another name) and a plan.
            if var sample = LessonLibrary.lesson("12-ode-to-joy-together") {
                sample.id = MyPieces.idPrefix + "sample"
                sample.title = "Sonatina (from my teacher)"
                try? PieceStore.save(sample)
                if spec == "recital" {
                    let cal = Calendar.current
                    RecitalStore.save(RecitalPlan(pieceID: sample.id, event: "Spring recital",
                                                  date: cal.date(byAdding: .day, value: 12, to: Date())!,
                                                  started: cal.date(byAdding: .day, value: -9, to: Date())!), for: player.currentID)
                    for s in Recital.sections(of: sample).prefix(3) {
                        modelContext.insert(LessonResult(lessonID: Recital.sectionID(sample.id, s, hand: .both), playedAt: Date().addingTimeInterval(-86_400 * 3),
                                                         stars: 3, accuracy: 0.9, wrongAttempts: 0, seconds: 60, profileID: player.currentID))
                    }
                    try? modelContext.save()
                }
                if spec == "recitalSetup" { RecitalStore.save(nil, for: player.currentID) }
            }
        }
        if spec == "bugs" {
            // A few slips on two pieces, over two days, and one squashed bug.
            for (piece, bars) in [("06-ode-to-joy", [5, 5, 2]), ("29-minuet-in-g", [3, 3, 3])] {
                for day in [2.0, 1.0] {
                    let r = LessonResult(lessonID: piece, playedAt: Date().addingTimeInterval(-86_400 * day), stars: 2, accuracy: 0.8,
                                         wrongAttempts: bars.count, seconds: 90, profileID: player.currentID)
                    r.slips = FixIt.encode(bars.map { FixIt.Spot(lessonID: piece, bar: $0) })
                    modelContext.insert(r)
                }
            }
            modelContext.insert(LessonResult(lessonID: FixIt.missionID(FixIt.Spot(lessonID: "01-middle-c", bar: 1)), playedAt: Date(),
                                             stars: 3, accuracy: 1, wrongAttempts: 0, seconds: 60, profileID: player.currentID,
                                             mode: "fixit", xp: FixIt.xp))
            try? modelContext.save()
        }
        if spec == "songBook" {
            modelContext.insert(SongChart(title: "Our favourite song", chords: "G D Em C\nG D C C", tempo: 100,
                                          profileID: player.currentID))
            try? modelContext.save()
        }
        if spec == "thenAndNow" {
            modelContext.insert(LessonResult(lessonID: "06-ode-to-joy", playedAt: Date(), stars: 3, accuracy: 1, wrongAttempts: 0,
                                             seconds: 60, profileID: player.currentID))
            for days in [21.0, 0.0] {
                let t = Take(profileID: player.currentID, pieceID: "06-ode-to-joy", title: "Ode to Joy", seconds: 34)
                t.recordedAt = Date().addingTimeInterval(-86_400 * days)
                modelContext.insert(t)
            }
            try? modelContext.save()
        }
        if spec == "concert" {
            let items = Concert.programme([("sam", "Sam", ["06-ode-to-joy", "04-hot-cross-buns"]),
                                           ("alex", "Alex", ["29-minuet-in-g"])])
            ConcertStore.save(ConcertPlan(title: "Winter Concert", date: Date().addingTimeInterval(86_400 * 4), items: items))
        }
        if spec == "noteSketch" { NoteSketchView.sample = true }
        if spec == "placementCheck" { PlacementView.sampleRung = 4 }
        if spec == "placementResult" { PlacementView.samplePassed = 10 }
        if spec == "placedPath" { player.setPlacement(Placement.result(passed: 10), for: player.currentID) }
        if spec == "noteSketchEdit" { NoteSketchView.sample = true; NoteSketchView.sampleEdit = true }
        if spec == "coach" {
            // A kid who keeps forgetting F♯ in G major, and is fine otherwise.
            var log: [SkillAttempt] = []
            for day in 0..<6 {
                let d = Date().addingTimeInterval(-86_400 * Double(day))
                for n in [60, 62, 64, 65, 67] {
                    log.append(SkillAttempt(date: d, lessonID: "smoke", expected: [n], hands: ["right"], previous: [n - 2]))
                }
                log.append(SkillAttempt(date: d, lessonID: "smoke", expected: [66], heard: day % 3 == 0 ? [] : [65],
                                        hands: ["right"], keySignature: 1, previous: [67]))
                log.append(SkillAttempt(date: d, lessonID: "smoke", expected: [48, 52, 55], heard: day == 1 ? [48, 52] : [],
                                        hands: ["left"], previous: [43]))
            }
            SkillStore.append(log, for: player.currentID)
        }
        if spec == "duet" { player.partner = DuetPartner(profileID: nil, name: "Alex", tint: .orange) }
        let parts = spec.split(separator: ":").map(String.init)
        let route: Route? = switch parts.first {
        case "lessons": .lessons
        case "path": .path
        case "studio": .studio
        case "recital", "recitalSetup": .recital
        case "myPieces": .myPieces
        case "breathe": .breathe
        case "bugs": .bugs
        case "partners": .partners
        case "detective": .detective
        case "thenAndNow": .thenAndNow
        case "melodyMaker": .melodyMaker
        case "scanMusic": .scanMusic
        case "scanFix": .scanMusic
        case "dynamics": .dynamics
        case "theory": .theory
        case "teacherReport": .teacherReport
        case "concert": .concert
        case "coach": .coach
        case "explore": .explore
        case "carols": .carols
        case "firstSong", "firstSongWalk", "firstSongDone": .firstSong
        case "noteSketch", "noteSketchEdit": .noteSketch
        case "placement", "placementCheck", "placementResult": .placement
        case "placedPath": .path
        case "duet": .learn(Duets.prefix + "06-ode-to-joy")
        case "fixit" where parts.count > 1: .fixIt(parts.dropFirst().joined(separator: ":"))
        case "perform" where parts.count > 1: .perform(parts[1], parts.count > 2 ? Int(parts[2]) ?? 100 : 100)
        case "drill" where parts.count > 1: .drill(parts[1])
        case "teach" where parts.count > 1: .teach(parts[1])
        case "learn" where parts.count > 1: .learn(parts[1])
        case "play" where parts.count > 1: .play(parts[1], parts.count > 2 ? Int(parts[2]) ?? 100 : 100)
        case "findTheNote": .findTheNote
        case "freePlay": .freePlay
        case "calibration": .calibration
        case "timingCheck": .timingCheck
        case "parent": .parent
        case "earLab": .earLab
        case "arcade": .arcade
        case "noteRush": .noteRush
        case "pipSays": .pipSays
        case "songBook": .songBook
        case "chartPractice": .chartPractice(ChartSpec(ChordCharts.starters[0]))
        case "jam": .jam(ChartSpec(ChordCharts.starters[5]))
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
        HStack(spacing: 12) {
            if profiles.isEmpty {
                Text("Who's playing? Add your name")
                    .font(.title3.bold())
                    .foregroundStyle(.secondary)
            }
            ForEach(profiles) { p in
                let selected = p.profileID == player.currentID
                Button { withAnimation(.bouncy) { player.currentID = p.profileID } } label: {
                    HStack(spacing: 10) {
                        Circle().fill(p.color.gradient).frame(width: 26, height: 26)
                            .overlay(Text(String(p.name.prefix(1))).font(.caption.bold()).foregroundStyle(.white))
                        Text(p.name).font(.title3.bold())
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.leading, 8).padding(.trailing, 18).padding(.vertical, 8)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .glassCapsule(tint: selected ? p.color : nil, interactive: true)
                    .scaleEffect(selected ? 1.06 : 1)
                }
                .buttonStyle(.plain)
                .contextMenu { Button("Edit", systemImage: "pencil") { editing = .edit(p) } }
            }
            if profiles.count < 6 {
                Button { editing = .new } label: {
                    Image(systemName: "plus").font(.title3.bold()).frame(width: 42, height: 42)
                        .glassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add a player")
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
        HStack(spacing: 16) {
            Label(streak == 1 ? "1 day in a row" : "\(streak) days in a row", systemImage: "flame.fill")
                .foregroundStyle(streak > 0 ? Color.orange : Color.secondary)
                .symbolEffect(.bounce, value: streak)
            Label("\(Int(today.rounded())) min today", systemImage: "clock.fill")
                .foregroundStyle(.secondary)
        }
        .font(.headline)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassCapsule()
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
            CardFace(title: title, subtitle: subtitle, symbol: symbol, color: color)
        }
        .buttonStyle(PressScale())
    }
}

/// The inside of a home card: a glowing icon, a title and a line.
private struct CardFace: View {
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(color.gradient).frame(width: 78, height: 78)
                    .shadow(color: color.opacity(0.55), radius: 16, y: 6)
                Image(systemName: symbol).font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
            }
            Text(title).font(.display(26, weight: .bold))
            Text(subtitle).font(.headline).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(cornerRadius: 32, tint: color.opacity(0.35), interactive: true)
    }
}

/// Springy press feedback for big glass buttons.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
    }
}

/// The parent screen opens on a one-second press, so a tap from a small
/// sibling does not wander in.
private struct GrownUpsButton: View {
    let open: () -> Void
    @State private var holding = false

    var body: some View {
        Label(holding ? "Keep holding…" : "Grown-ups (hold)", systemImage: "person.2.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassCapsule(interactive: true)
            .scaleEffect(holding ? 0.94 : 1)
            .animation(.spring(duration: 1.0), value: holding)
            .onLongPressGesture(minimumDuration: 1.0, perform: open) { pressing in holding = pressing }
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
            Label("Piano Teacher needs the microphone. Turn it on in Settings > Privacy > Microphone.", systemImage: "mic.slash.fill")
                .font(.headline)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .glassCapsule(tint: .red)
        case .failed(let message):
            Label("The microphone did not start: \(message)", systemImage: "mic.slash.fill")
                .font(.headline)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .glassCapsule(tint: .red)
        case .stopped, .running:
            EmptyView()
        }
    }
}

/// The big "keep going" card at the top of home: Pip, the next lesson on
/// the path, and today's XP.
private struct ContinueHero: View {
    let results: [LessonResult]
    let open: (Route) -> Void
    @Environment(PlayerState.self) private var player
    @Query(sort: \SongChart.createdAt, order: .reverse) private var charts: [SongChart]

    var body: some View {
        let favourite = charts.first { $0.profileID == player.currentID || $0.profileID == nil }?.title
        let snap = StudioSnapshot.make(results: results, profileID: player.currentID, owns: player.owns,
                                       favouriteSong: favourite)
        let allDone = snap.doneToday == snap.plan.count
        let goal = nextGoal(snap.records)
        let line = BuddyMemory.greeting(buddy: player.buddy, name: player.name, records: snap.records,
                                        goal: goal, now: Date())
        HStack(alignment: .center, spacing: 22) {
            // The teacher, and what it remembers.
            Pip(mood: allDone ? .cheering : .talking, size: 118)
            VStack(alignment: .leading, spacing: 14) {
                Text(line)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.interpolate)
                Button { open(.studio) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: allDone ? "checkmark.circle.fill" : "play.circle.fill").font(.title2)
                        Text(allDone ? "All done today. See you tomorrow!"
                                     : snap.records.allSatisfy { $0.mode == "placed" } ? "Start my first lesson"
                                     : snap.doneToday == 0 ? "Start today's practice" : "Keep going")
                            .font(.title3.bold())
                        if !allDone {
                            Text("\(snap.doneToday) of \(snap.plan.count) · \(snap.minutesLeft) min")
                                .font(.headline.monospacedDigit()).opacity(0.85)
                        }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                }
                .glassButton(prominent: !allDone, tint: allDone ? .green : player.tint)
                .controlSize(.large)
                .accessibilityLabel("Today's practice with \(player.buddy.name)")
            }
            Spacer(minLength: 8)
            GoalCard(goal: goal, tint: player.tint) { open(route(for: goal)) }
        }
        .padding(.horizontal, 26).padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .glassPanel(cornerRadius: 34, tint: player.tint.opacity(0.25))
        .task(id: "\(player.currentID?.uuidString ?? "")-\(snap.doneToday)-\(goal.daysLeft ?? -1)") {
            let start = Calendar.current.startOfDay(for: Date())
            Reminders.refresh(buddy: player.buddy, name: player.name, goal: goal,
                              practisedToday: snap.records.contains { $0.date >= start && $0.isPlaying })
        }
    }

    private func nextGoal(_ records: [PlayRecord]) -> NextGoal {
        let recital: (plan: RecitalPlan, pieceTitle: String, progress: Double)? = RecitalStore.load(player.currentID).flatMap { plan in
            guard let piece = LessonLibrary.lesson(plan.pieceID) else { return nil }
            let p = Recital.progress(plan, records: records)?.fraction ?? 0
            return (plan, piece.title, p)
        }
        let concert: (plan: ConcertPlan, myPieces: Int)? = ConcertStore.load().map { c in
            (c, c.items.filter { $0.performerID == player.currentID?.uuidString && !$0.played }.count)
        }
        return BuddyMemory.nextGoal(records: records, recital: recital, concert: concert, now: Date())
    }

    private func route(for goal: NextGoal) -> Route {
        switch goal.kind {
        case .recital: .recital
        case .concert: .concert
        case .exam, .homework, .firstSteps: .studio
        }
    }
}

/// The next real thing we're working toward: a countdown and how ready.
private struct GoalCard: View {
    let goal: NextGoal
    let tint: Color
    let action: () -> Void

    private var icon: String {
        switch goal.kind {
        case .recital: "music.mic"
        case .concert: "ticket.fill"
        case .exam: "graduationcap.fill"
        case .homework: "checklist"
        case .firstSteps: "sparkles"
        }
    }
    private var label: String {
        switch goal.kind {
        case .recital: "GETTING READY FOR"
        case .concert: "COMING UP"
        case .exam: "WORKING TOWARD"
        case .homework: "THIS WEEK"
        case .firstSteps: "START HERE"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    Circle().stroke(tint.opacity(0.18), lineWidth: 8)
                    Circle().trim(from: 0, to: max(0.02, goal.progress))
                        .stroke(tint.gradient, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if let days = goal.daysLeft, days > 0 {
                        VStack(spacing: -2) {
                            Text("\(days)").font(.system(size: 30, weight: .heavy, design: .rounded)).monospacedDigit()
                            Text(days == 1 ? "day" : "days").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                    } else {
                        Image(systemName: goal.daysLeft == 0 ? "star.fill" : icon)
                            .font(.title).foregroundStyle(tint)
                    }
                }
                .frame(width: 86, height: 86)
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(.caption.weight(.heavy)).foregroundStyle(tint)
                    Text(goal.title).font(.display(26)).lineLimit(2).minimumScaleFactor(0.8)
                    Text(goal.daysLeft == 0 ? "It's today! You've got this." : goal.detail)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(width: 210, alignment: .leading)
            }
            .padding(16)
            .glassPanel(cornerRadius: 26, interactive: true)
        }
        .buttonStyle(PressScale())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label.capitalized) \(goal.title). \(goal.countdown ?? goal.detail)")
    }
}
