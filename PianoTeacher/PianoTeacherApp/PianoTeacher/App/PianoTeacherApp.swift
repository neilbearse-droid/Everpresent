import SwiftData
import SwiftUI

@main
struct PianoTeacherApp: App {
    @State private var ear: EarSession
    @State private var voice: VoiceCommands
    @State private var player = PlayerState()

    init() {
        let ear = EarSession()
        _ear = State(initialValue: ear)
        _voice = State(initialValue: VoiceCommands(ear: ear))
        MusicFont.register()
        PieceStore.loadAll()
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .overlay { ListenCue() }
                .environment(ear)
                .environment(voice)
                .environment(player)
        }
        .modelContainer(for: [PianoSetup.self, LessonResult.self, Profile.self, PracticeLog.self, SongChart.self, Take.self])
    }
}
