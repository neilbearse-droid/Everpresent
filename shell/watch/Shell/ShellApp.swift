import ShellCore
import SwiftUI
import WatchKit

final class AppDelegate: NSObject, WKApplicationDelegate {
    weak var model: AppModel?

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            if let urlTask = task as? WKURLSessionRefreshBackgroundTask,
               urlTask.sessionIdentifier == BackgroundUploader.identifier {
                // Re-attach to the background session; completion arrives via its delegate.
                Task { @MainActor in self.model?.uploader.handle(urlTask) }
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}

@main
struct ShellApp: App {
    @WKApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onAppear { delegate.model = model }
                .task { await model.activate() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: Task { await model.activate() }
            case .background: model.enteredBackground()
            default: break
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.paired {
            NavigationStack(path: $model.path) {
                HomeView()
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .agents: AgentListView()
                        case .recording: RecordingView(recorder: model.recorder)
                        case let .job(id): JobView(id: id)
                        case .inbox: InboxView()
                        case .settings: SettingsView()
                        }
                    }
            }
        } else {
            PairingView()
        }
    }
}
