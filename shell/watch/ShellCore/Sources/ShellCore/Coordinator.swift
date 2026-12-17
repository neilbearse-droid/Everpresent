import Foundation

/// Outcome of an Ask from Review.
public enum AskOutcome: Equatable, Sendable {
    case accepted(LocalJob)
    /// Saved on the watch; will resend with the same Idempotency-Key.
    case savedOffline(LocalJob)
    /// The transcript names a different agent than the one selected.
    case needsClarification(addressee: String)
    case rejected(ServerError)
}

/// Drives a job through upload, review, ask and answer. Every step persists
/// first and talks to the Mac second, and every resend reuses the same IDs,
/// so a retry after a lost acknowledgement can never create a second job or
/// a second paid request.
public final class JobCoordinator: @unchecked Sendable {
    public let store: JobStore
    public var api: APIClient
    public var clock: @Sendable () -> Date
    public var retention: TimeInterval = 24 * 3600

    public init(store: JobStore, api: APIClient, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.api = api
        self.clock = clock
    }

    // MARK: capture

    /// Records a finished clip as an unsent job before any transfer starts.
    @discardableResult
    public func saveRecording(
        file: URL, agent: String, threadId: String?, workspaceId: String?,
        contentType: String = "audio/mp4", incomplete: Bool, duration: Double
    ) throws -> LocalJob {
        let job = LocalJob(
            selectedAgent: agent, threadId: threadId, workspaceId: workspaceId, audioFile: nil,
            contentType: contentType, incomplete: incomplete, durationSeconds: duration, now: clock()
        )
        return try store.adoptRecording(at: file, job: job)
    }

    // MARK: upload

    /// Sends (or resends) the clip. Same job ID and same bytes: the Mac
    /// returns the existing job instead of making a new one.
    @discardableResult
    public func upload(_ id: UUID) async throws -> LocalJob? {
        guard let job = store.job(id), job.phase != .server,
              let url = store.audioURL(for: job) else { return store.job(id) }
        let data = try Data(contentsOf: url)
        try store.update(id, now: clock()) { $0.phase = .uploading; $0.notice = nil }
        do {
            let dto = try await api.putAudio(job, audio: data)
            return try applyServer(id, dto)
        } catch let e as APIError {
            return try handleUploadError(id, e)
        }
    }

    /// Called by the background-transfer delegate when a file-backed upload finishes.
    public func uploadFinished(_ id: UUID, status: Int, body: Data) throws -> LocalJob? {
        if (200..<300).contains(status), let dto = try? JSON.decoder.decode(JobDTO.self, from: body) {
            return try applyServer(id, dto)
        }
        if status == 401 { return try handleUploadError(id, .unauthorized) }
        if let env = try? JSON.decoder.decode(ErrorEnvelope.self, from: body) {
            return try handleUploadError(id, .server(status: status, env.error))
        }
        return try handleUploadError(id, .unreachable)
    }

    private func handleUploadError(_ id: UUID, _ e: APIError) throws -> LocalJob? {
        switch e {
        case .unreachable, .decoding:
            return try store.update(id, now: clock()) { $0.phase = .unsent; $0.notice = APIError.unreachable.userMessage }
        case .unauthorized:
            return try store.update(id, now: clock()) { $0.phase = .unsent; $0.notice = e.userMessage }
        case let .server(status, err):
            if status >= 500 {
                return try store.update(id, now: clock()) { $0.phase = .unsent; $0.notice = APIError.unreachable.userMessage }
            }
            // The Mac refused this upload for good (type, size, conflict).
            return try store.update(id, now: clock()) { $0.phase = .unsent; $0.localError = err; $0.notice = err.message }
        }
    }

    @discardableResult
    func applyServer(_ id: UUID, _ dto: JobDTO) throws -> LocalJob? {
        let updated = try store.update(id, now: clock()) {
            $0.phase = .server
            $0.server = dto
            $0.notice = nil
            $0.localError = nil
            $0.threadId = dto.threadId
            $0.workspaceId = dto.workspaceId
        }
        // Watch audio goes once a transcript is safely on the Mac.
        if [.review, .queued, .working, .ready].contains(dto.state) || (dto.state == .failed && dto.error?.stage == "ask") {
            try store.deleteAudio(id)
        }
        if [.expired, .cancelled].contains(dto.state) {
            try store.deleteAudio(id)
        }
        return updated.flatMap { store.job($0.id) }
    }

    // MARK: status

    @discardableResult
    public func refresh(_ id: UUID) async throws -> LocalJob? {
        guard let job = store.job(id) else { return nil }
        if job.pendingAsk != nil { return try await resendAsk(id) }
        guard job.phase == .server else { return job }
        do {
            return try applyServer(id, try await api.job(id))
        } catch let APIError.server(status, err) where status == 404 {
            // Gone from the Mac (expired or cleared there): keep a local tombstone.
            return try store.update(id, now: clock()) {
                $0.server?.state = .expired
                $0.server?.error = ServerError(code: "expired", message: err.message, retryable: false)
            }
        } catch APIError.unreachable {
            return try store.update(id, now: clock()) { $0.notice = APIError.unreachable.userMessage }
        }
    }

    /// Polls while the app is active, quickly at first (see PollSchedule),
    /// until the job settles or the time budget runs out. Never an
    /// open-ended spinner.
    public func poll(
        _ id: UUID, schedule: PollSchedule = PollSchedule(), budget: TimeInterval = 300,
        sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) async throws -> LocalJob? {
        var waited: TimeInterval = 0
        while waited < budget {
            guard let j = try await refresh(id) else { return nil }
            if j.isSettled { return j }
            if j.phase == .unsent || j.notice == APIError.unreachable.userMessage { return j }
            let d = schedule.interval(after: waited)
            try await sleep(d)
            waited += d
        }
        return store.job(id)
    }

    // MARK: review

    public func saveDraft(_ id: UUID, text: String) throws {
        try store.update(id, now: clock()) { $0.draftText = text }
    }

    public func ask(_ id: UUID, text: String, agent: String, addresseeConfirmed: Bool = false) async throws -> AskOutcome {
        guard let job = store.job(id), let s = job.server, s.state == .review else {
            return .rejected(ServerError(code: "invalid_state", message: "This can't be sent from its current state.", retryable: false))
        }
        let body = AskBody(text: text, selectedAgent: agent, transcriptRevision: s.transcriptRevision, addresseeConfirmed: addresseeConfirmed)
        let key = job.askKey ?? UUID().uuidString
        try store.update(id, now: clock()) {
            $0.askKey = key
            $0.pendingAsk = body
            $0.selectedAgent = agent
        }
        return try await sendAsk(id, body: body, key: key)
    }

    private func sendAsk(_ id: UUID, body: AskBody, key: String) async throws -> AskOutcome {
        do {
            let dto = try await api.ask(id, body: body, key: key)
            try store.update(id, now: clock()) { $0.pendingAsk = nil; $0.draftText = nil }
            guard let j = try applyServer(id, dto) else { return .rejected(ServerError(code: "missing", message: "", retryable: false)) }
            return .accepted(j)
        } catch APIError.unreachable {
            let j = try store.update(id, now: clock()) { $0.notice = APIError.unreachable.userMessage }
            return .savedOffline(j!)
        } catch let APIError.server(_, err) {
            // Not sent: drop the pending Ask and a fresh key next time.
            try store.update(id, now: clock()) {
                $0.pendingAsk = nil
                $0.askKey = nil
                $0.notice = nil
            }
            if err.code == "addressee_conflict", let who = err.addressee {
                return .needsClarification(addressee: who)
            }
            if err.code == "stale_revision" { _ = try? await refresh(id) }
            return .rejected(err)
        }
    }

    private func resendAsk(_ id: UUID) async throws -> LocalJob? {
        guard let j = store.job(id), let body = j.pendingAsk, let key = j.askKey else { return store.job(id) }
        _ = try await sendAsk(id, body: body, key: key)
        return store.job(id)
    }

    /// Explicit retry after a recoverable failure. One stable key per failure.
    public func retry(_ id: UUID) async throws -> LocalJob? {
        guard let job = store.job(id) else { return nil }
        if job.phase != .server {
            try store.update(id, now: clock()) { $0.localError = nil }
            return try await upload(id)
        }
        guard job.server?.state == .failed, job.server?.error?.retryable == true else { return job }
        let key = job.retryKey ?? UUID().uuidString
        try store.update(id, now: clock()) { $0.retryKey = key }
        do {
            let dto = try await api.retry(id, key: key)
            try store.update(id, now: clock()) { $0.retryKey = nil }
            return try applyServer(id, dto)
        } catch APIError.unreachable {
            return try store.update(id, now: clock()) { $0.notice = APIError.unreachable.userMessage }
        }
    }

    public func markRead(_ id: UUID) throws {
        try store.update(id, now: clock()) { $0.read = true }
    }

    // MARK: discard and history

    /// Removes local content at once, then tells the Mac. Returns true if
    /// the Mac had already started processing (so the user is told).
    @discardableResult
    public func discard(_ id: UUID) async throws -> Bool {
        guard let job = store.job(id) else { return false }
        let known = job.phase == .server || job.phase == .uploading
        try store.remove(id)
        guard known else { return false }
        let sid = id.uuidString.lowercased()
        do {
            let r = try await api.delete(sid)
            return r.processingStarted
        } catch APIError.unreachable {
            try store.queueServerDelete(sid)
            return job.server?.processingStarted ?? false
        } catch APIError.server(404, _) {
            return false
        }
    }

    public func clearHistory() async throws {
        try store.removeAll()
        try store.setPendingClearHistory(true)
        try await flushPending()
    }

    /// Sends deletes and clears that were saved while offline.
    public func flushPending() async throws {
        if store.pendingClearHistory {
            do {
                try await api.clearHistory()
                try store.setPendingClearHistory(false)
            } catch APIError.unreachable { return }
        }
        for sid in store.pendingDeletes {
            do {
                _ = try await api.delete(sid)
                try store.clearPendingDelete(sid)
            } catch APIError.unreachable {
                return
            } catch APIError.server(404, _) {
                try store.clearPendingDelete(sid)
            }
        }
    }

    // MARK: launch, resume, refresh

    /// Reconciles with the Mac before replaying anything: pending deletes,
    /// then unsent clips (same IDs), then pending asks (same keys), then the
    /// device's inbox from the server.
    public func reconcile() async throws {
        try expire()
        try await flushPending()
        for j in store.all() where j.phase == .uploading || j.phase == .recording {
            // A transfer was cut short by suspension: it's unsent until proven otherwise.
            try store.update(j.id, now: clock()) { $0.phase = .unsent }
        }
        for j in store.all() where j.phase == .unsent && j.localError == nil {
            if try await upload(j.id)?.notice == APIError.unreachable.userMessage { return }
        }
        for j in store.all() where j.pendingAsk != nil {
            _ = try await resendAsk(j.id)
        }
        var cursor: String?
        var seen = Set<UUID>()
        repeat {
            let page: JobList
            do { page = try await api.jobs(cursor: cursor) } catch APIError.unreachable { return }
            for dto in page.items {
                guard let id = UUID(uuidString: dto.id) else { continue }
                seen.insert(id)
                if store.job(id) == nil {
                    var j = LocalJob(
                        id: id, selectedAgent: dto.selectedAgent, threadId: dto.threadId, workspaceId: dto.workspaceId,
                        audioFile: nil, contentType: "audio/mp4", incomplete: dto.incomplete, durationSeconds: 0, now: clock()
                    )
                    j.phase = .server
                    j.server = dto
                    try store.upsert(j)
                } else if store.job(id)?.pendingAsk == nil {
                    try applyServer(id, dto)
                }
            }
            cursor = page.nextCursor
        } while cursor != nil
        _ = seen
    }

    /// Local retention: unsent audio and conversations older than 24 hours go.
    public func expire() throws {
        let now = clock()
        for j in store.all() where now.timeIntervalSince(j.createdAt) > retention {
            if j.phase != .server || j.status == .awaitingReview {
                try store.deleteAudio(j.id)
                try store.update(j.id, now: now) {
                    $0.phase = .server
                    if $0.server == nil {
                        $0.server = JobDTO.localPlaceholder(id: j.id, agent: j.selectedAgent, state: .expired)
                    } else {
                        $0.server?.state = .expired
                    }
                    $0.server?.transcript = nil
                    $0.draftText = nil
                    $0.pendingAsk = nil
                }
            } else {
                try store.remove(j.id)
            }
        }
    }
}

extension JobDTO {
    static func localPlaceholder(id: UUID, agent: String, state: ServerState) -> JobDTO {
        JobDTO(
            id: id.uuidString.lowercased(), threadId: "", workspaceId: "", state: state, selectedAgent: agent,
            assignedAgent: nil, addressee: nil, incomplete: false, transcript: nil, transcriptRevision: 0,
            confirmedText: nil, summary: nil, details: nil, dataGaps: [], snapshotDate: nil, actionStatus: nil,
            provider: nil, profileRevision: nil, processingStarted: false,
            error: ServerError(code: "expired", message: "This expired after 24 hours.", retryable: false),
            createdAt: "", updatedAt: ""
        )
    }
}
