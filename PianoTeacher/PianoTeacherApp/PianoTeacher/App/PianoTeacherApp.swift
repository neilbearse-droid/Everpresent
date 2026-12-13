import SwiftData
import SwiftUI

@main
struct PianoTeacherApp: App {
    @State private var ear = EarSession()
    @State private var player = PlayerState()

    init() {
        MusicFont.register()
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(ear)
                .environment(player)
        }
        .modelContainer(for: [PianoSetup.self, LessonResult.self, Profile.self, PracticeLog.self, SongChart.self])
    }
}
