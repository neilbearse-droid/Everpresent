import PianoLessons
import SwiftData
import SwiftUI

enum Route: Hashable {
    case lessons
    case learn(String)   // lesson id
    case findTheNote, calibration, earLab, fixtureRecorder
}

struct HomeView: View {
    @Environment(EarSession.self) private var ear
    @Environment(\.modelContext) private var modelContext
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 32) {
                Text("Piano Teacher")
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    // EarLab is a grown-up tool: long-press the title to open it.
                    .onLongPressGesture(minimumDuration: 1.2) { path.append(.earLab) }

                if ear.calibration == nil {
                    Label("Set up the piano first so I can hear it properly.", systemImage: "exclamationmark.circle")
                        .font(.title3)
                        .foregroundStyle(.orange)
                }

                HStack(spacing: 24) {
                    HomeCard(title: "Learn", subtitle: "Lessons and songs, one note at a time", symbol: "music.note.list", color: .green) {
                        path.append(.lessons)
                    }
                    HomeCard(title: "Find the Note", subtitle: "A note appears. Play it!", symbol: "music.note", color: .blue) {
                        path.append(.findTheNote)
                    }
                    HomeCard(title: "Set Up the Piano", subtitle: "Teach me what your piano sounds like", symbol: "slider.horizontal.3", color: .purple) {
                        path.append(.calibration)
                    }
                    #if DEBUG
                    HomeCard(title: "EarLab", subtitle: "Debug: what the iPad hears", symbol: "waveform", color: .gray) {
                        path.append(.earLab)
                    }
                    #endif
                }
                .frame(maxHeight: 260)
            }
            .padding(40)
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
                case .findTheNote: FindTheNoteView()
                case .calibration: CalibrationView()
                case .earLab: EarLabView(path: $path)
                case .fixtureRecorder: FixtureRecorderView()
                }
            }
        }
        .task {
            if ear.calibration == nil { ear.apply(PianoSetup.latest(in: modelContext)) }
        }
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
            VStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 52))
                Text(title).font(.title.bold())
                Text(subtitle).font(.headline).multilineTextAlignment(.center).opacity(0.85)
            }
            .foregroundStyle(.white)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 28))
        }
        .buttonStyle(.plain)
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
