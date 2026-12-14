import Foundation
import ShellCore
import SwiftUI

enum Route: Hashable {
    case agents
    case recording
    case job(UUID)
    case inbox
    case settings
}

@MainActor
final class AppModel: ObservableObject {
    @Published var path: [Route] = []
    @Published var roster = Roster(agents: AppModel.offlineRoster)
    @Published var rosterDemo = false
    @Published var rosterWarnings: [String] = []
    @Published var inbox: [LocalJob] = []
    @Published var paired: Bool
    @Published var banner: String?
    /// Conversation the next recording continues (Follow up), or nil for new.
    @Published var followUpThread: String?
    @Published var followUpAgent: String?

    let recorder = Recorder()
    let uploader = BackgroundUploader()
    let coordinator: JobCoordinator
    private var polls: [UUID: Task<Void, Never>] = [:]

    /// Until the Mac answers, the roster is just Splinter: nothing is invented.
    static let offlineRoster = [AgentDTO(id: "splinter", displayName: "Splinter", role: "Routing and synthesis",
                                         accent: "#F2A93B", favourite: true)]

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shell", isDirectory: true)
        let store = try! JobStore(directory: dir)
        let token = Keychain.load()
        let base = Preferences.serviceURL ?? URL(string: "https://shell.invalid")!
        coordinator = JobCoordinator(store: store, api: APIClient(transport: URLSessionTransport(baseURL: base), token: token))
        paired = token != nil && Preferences.serviceURL != nil
        recorder.onFinish = { [weak self] f in self?.recordingFinished(f) }
        uploader.onFinished = { [weak self] id, status, body in
            Task { @MainActor in
                guard let self else { return }
                _ = try? self.coordinator.uploadFinished(id, status: status, body: body)
                self.reload()
            }
        }
        reload()
    }

    // MARK: lifecycle

    func reload() {
        inbox = coordinator.store.inbox()
    }

    var pendingCount: Int {
        inbox.filter { [.unsent, .awaitingReview, .unread, .failed].contains($0.status) }.count
    }

    /// Launch, resume and manual refresh: reconcile before replaying anything.
    func activate() async {
        guard paired else { return }
        await loadAgents()
        try? await coordinator.reconcile()
        reload()
    }

    func enteredBackground() {
        if recorder.isRecording { recorder.stop(incomplete: true) }
        for job in coordinator.store.all() where job.phase == .unsent && job.localError == nil {
            guard let file = coordinator.store.audioURL(for: job),
                  let transport = coordinator.api.transport as? URLSessionTransport else { continue }
            let req = transport.urlRequest(coordinator.api.uploadRequest(for: job, audio: nil))
            uploader.enqueue(job, file: file, request: req)
        }
    }

    func loadAgents() async {
        do {
            let list = try await coordinator.api.agents(workspace: Preferences.workspace)
            roster.update(agents: list.agents)
            rosterDemo = list.demo
            rosterWarnings = list.warnings
            banner = nil
        } catch let e as APIError {
            banner = e.userMessage
            if e == .unauthorized { paired = false }
        } catch {}
    }

    // MARK: pairing

    func pair(serviceURL: String, code: String) async -> String? {
        guard let url = URL(string: serviceURL.trimmingCharacters(in: .whitespaces)), url.scheme == "https" else {
            return "Enter the Mac's https:// address."
        }
        let api = APIClient(transport: URLSessionTransport(baseURL: url), token: nil)
        do {
            let result = try await api.pair(code: code, deviceName: "Apple Watch Ultra")
            Keychain.save(result.token)
            Preferences.serviceURL = url
            coordinator.api = APIClient(transport: URLSessionTransport(baseURL: url), token: result.token)
            paired = true
            await activate()
            return nil
        } catch let e as APIError {
            return e.userMessage
        } catch {
            return "Pairing failed. Try again."
        }
    }

    func unpair() {
        Keychain.delete()
        paired = false
    }

    // MARK: selection

    func select(_ id: String) {
        if id != roster.selectedID { newConversation() }
        roster.select(id)
    }

    func crownStep(_ delta: Int) {
        let before = roster.selectedID
        roster.step(delta)
        if roster.selectedID != before {
            newConversation()  // a different agent is a different conversation
            HapticsBridge.click()
        }
    }

    func newConversation() {
        followUpThread = nil
        followUpAgent = nil
    }

    func followUp(_ job: LocalJob) {
        followUpThread = job.server?.threadId
        followUpAgent = job.displayAgent
        roster.select(job.displayAgent)
        path = [.recording]
        Task { await startRecording() }
    }

    // MARK: recording

    func startRecording() async {
        if recorder.permission != .granted {
            guard await recorder.requestPermission() else {
                banner = "Microphone access is off. Turn it on in Settings, Privacy, Microphone."
                path = []
                return
            }
        }
        do {
            try recorder.start()
        } catch {
            banner = "Couldn't start the microphone. Try again."
            path = []
        }
    }

    private func recordingFinished(_ f: Recorder.Finished) {
        let agent = followUpAgent ?? roster.selectedID
        do {
            let job = try coordinator.saveRecording(
                file: f.url, agent: agent, threadId: followUpThread, workspaceId: Preferences.workspace,
                incomplete: f.incomplete, duration: f.duration
            )
            reload()
            path = [.job(job.id)]
            send(job.id)
        } catch {
            banner = "Couldn't save the recording."
        }
    }

    /// Debug builds: inject a bundled fixture clip instead of the microphone.
    func useSampleClip(_ name: String) {
        guard let src = Bundle.main.url(forResource: name, withExtension: "m4a") else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sample-\(UUID().uuidString).m4a")
        try? FileManager.default.copyItem(at: src, to: tmp)
        recordingFinished(.init(url: tmp, duration: 3, incomplete: false))
    }

    // MARK: jobs

    func job(_ id: UUID) -> LocalJob? { coordinator.store.job(id) }

    func send(_ id: UUID) {
        poll(id) { c in _ = try await c.upload(id) }
    }

    func retry(_ id: UUID) {
        poll(id) { c in _ = try await c.retry(id) }
    }

    func refresh(_ id: UUID) {
        poll(id) { _ in }
    }

    /// Polls only while the screen is up; cancelled when the user leaves.
    private func poll(_ id: UUID, first: @escaping (JobCoordinator) async throws -> Void) {
        polls[id]?.cancel()
        let c = coordinator
        polls[id] = Task { [weak self] in
            try? await first(c)
            self?.reload()
            _ = try? await c.poll(id)
            self?.reload()
            if c.store.job(id)?.status == .unread { HapticsBridge.success() }
        }
    }

    func stopPolling(_ id: UUID) {
        polls[id]?.cancel()
        polls[id] = nil
    }

    func saveDraft(_ id: UUID, text: String) {
        try? coordinator.saveDraft(id, text: text)
        reload()
    }

    func ask(_ id: UUID, text: String, agent: String, confirmed: Bool = false) async -> AskOutcome? {
        let outcome = try? await coordinator.ask(id, text: text, agent: agent, addresseeConfirmed: confirmed)
        reload()
        if case .accepted(_)? = outcome { refresh(id) }
        return outcome
    }

    func discard(_ id: UUID) async -> Bool {
        stopPolling(id)
        let started = (try? await coordinator.discard(id)) ?? false
        reload()
        return started
    }

    func recordAgain(_ id: UUID) async {
        let agent = job(id)?.selectedAgent
        _ = await discard(id)
        if let agent { roster.select(agent) }
        path = [.recording]
        await startRecording()
    }

    func markRead(_ id: UUID) {
        try? coordinator.markRead(id)
        reload()
    }

    func clearHistory() async {
        try? await coordinator.clearHistory()
        reload()
    }

    func name(_ id: String?) -> String { roster.name(for: id) }

    func agent(_ id: String?) -> AgentDTO? { roster.agents.first { $0.id == id } }
}
