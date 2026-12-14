import Foundation

/// Where a job is from the watch's point of view. The server's own states
/// only apply once it has acknowledged the upload.
public enum LocalPhase: String, Codable, Sendable {
    case recording   // capture in progress (or interrupted before it was saved)
    case unsent      // saved on the watch, not yet acknowledged by the Mac
    case uploading   // transfer in flight
    case server      // the Mac has it; see `server`
}

/// Inbox categories. Each has a text label: no colour-only signals.
public enum InboxStatus: String, Sendable, CaseIterable {
    case unsent, uploading, awaitingReview, working, unread, answered, failed, expired

    public var label: String {
        switch self {
        case .unsent: return "Unsent"
        case .uploading: return "Sending"
        case .awaitingReview: return "Check transcript"
        case .working: return "Working"
        case .unread: return "New reply"
        case .answered: return "Read"
        case .failed: return "Failed"
        case .expired: return "Expired"
        }
    }
}

public struct LocalJob: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var phase: LocalPhase
    public var selectedAgent: String
    public var threadId: String?
    public var workspaceId: String?
    /// File name inside the store's audio folder, while the watch still owns the clip.
    public var audioFile: String?
    public var contentType: String
    public var incomplete: Bool
    public var durationSeconds: Double
    public var createdAt: Date
    public var updatedAt: Date
    public var server: JobDTO?
    /// Stable Idempotency-Key for Ask, kept until the job ends.
    public var askKey: String?
    /// An Ask composed but not yet acknowledged; resent with the same key.
    public var pendingAsk: AskBody?
    public var retryKey: String?
    /// Human-readable transport problem, e.g. "Saved on watch. Mac unavailable."
    public var notice: String?
    /// A local-only failure (the Mac refused the upload outright).
    public var localError: ServerError?
    public var read: Bool
    /// Text edited on Review and not yet sent.
    public var draftText: String?

    public init(
        id: UUID = UUID(), selectedAgent: String, threadId: String?, workspaceId: String?,
        audioFile: String?, contentType: String, incomplete: Bool, durationSeconds: Double,
        now: Date
    ) {
        self.id = id
        self.phase = .unsent
        self.selectedAgent = selectedAgent
        self.threadId = threadId
        self.workspaceId = workspaceId
        self.audioFile = audioFile
        self.contentType = contentType
        self.incomplete = incomplete
        self.durationSeconds = durationSeconds
        self.createdAt = now
        self.updatedAt = now
        self.read = false
    }

    public var status: InboxStatus? {
        if localError != nil { return .failed }
        switch phase {
        case .recording, .unsent: return .unsent
        case .uploading: return .uploading
        case .server: break
        }
        guard let s = server else { return .unsent }
        if pendingAsk != nil { return .unsent }
        switch s.state {
        case .received, .transcribing, .queued, .working: return .working
        case .review: return .awaitingReview
        case .ready: return read ? .answered : .unread
        case .failed: return .failed
        case .expired: return .expired
        case .cancelled: return nil
        }
    }

    /// The step shown while waiting, from real state only.
    public var stepLabel: String {
        switch phase {
        case .recording: return "Recording"
        case .unsent: return notice ?? "Saved on watch"
        case .uploading: return "Sending audio"
        case .server: break
        }
        if pendingAsk != nil { return notice ?? "Sending" }
        switch server?.state {
        case .received?: return "Sending audio"
        case .transcribing?: return "Transcribing"
        case .review?: return "Ready to review"
        case .queued?: return "Queued on the Mac"
        case .working?: return "Working"
        case .ready?: return "Reply ready"
        case .failed?: return server?.error?.message ?? "Failed"
        case .expired?: return "Expired"
        case .cancelled?: return "Discarded"
        case nil: return "Saved on watch"
        }
    }

    public var isSettled: Bool {
        guard phase == .server, pendingAsk == nil, let s = server else { return false }
        return [.review, .ready, .failed, .expired, .cancelled].contains(s.state)
    }

    /// The agent who actually took the work, falling back to the selection.
    public var displayAgent: String { server?.assignedAgent ?? selectedAgent }

    public var transcriptForReview: String { draftText ?? server?.transcript ?? "" }
}
