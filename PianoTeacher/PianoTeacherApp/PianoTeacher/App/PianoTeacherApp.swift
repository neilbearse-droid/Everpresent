import SwiftData
import SwiftUI

@main
struct PianoTeacherApp: App {
    @State private var ear = EarSession()

    init() {
        MusicFont.register()
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(ear)
        }
        .modelContainer(for: [PianoSetup.self, LessonResult.self])
    }
}
