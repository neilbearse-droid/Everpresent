import Foundation

/// Server-side job states (contracts/openapi.json).
public enum ServerState: String, Codable, Sendable, CaseIterable {
    case received, transcribing, review, queued, working, ready, failed, cancelled, expired
}

public struct ServerError: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var retryable: Bool
    public var stage: String?
    public var addressee: String?

    public init(code: String, message: String, retryable: Bool, stage: String? = nil, addressee: String? = nil) {
        self.code = code
        self.message = message
        self.retryable = retryable
        self.stage = stage
        self.addressee = addressee
    }
}

public struct ErrorEnvelope: Codable, Sendable {
    public var error: ServerError
}

public struct JobDTO: Codable, Equatable, Sendable {
    public var id: String
    public var threadId: String
    public var workspaceId: String
    public var state: ServerState
    public var selectedAgent: String
    public var assignedAgent: String?
    public var addressee: String?
    public var incomplete: Bool
    public var transcript: String?
    public var transcriptRevision: Int
    public var confirmedText: String?
    public var summary: String?
    public var details: String?
    public var dataGaps: [String]
    public var snapshotDate: String?
    public var actionStatus: String?
    public var provider: String?
    public var profileRevision: String?
    public var processingStarted: Bool
    /// While working: what the agent is doing now, e.g. "Checking Asana".
    public var progress: String? = nil
    public var error: ServerError?
    public var createdAt: String
    public var updatedAt: String

    /// A reply from the mock provider: never presented as a live answer.
    public var isMock: Bool { provider == "mock" }
}

public struct JobList: Codable, Sendable {
    public var items: [JobDTO]
    public var nextCursor: String?
}

public struct AgentDTO: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var role: String
    public var aliases: [String]
    public var accent: String
    public var favourite: Bool
    public var available: Bool
    public var demo: Bool
    public var capabilities: [String: Bool]
    public var profileRevision: String
    public var missingDependencies: [String]

    public init(
        id: String, displayName: String, role: String = "", aliases: [String] = [],
        accent: String = "#FFFFFF", favourite: Bool = false, available: Bool = true,
        demo: Bool = false, capabilities: [String: Bool] = [:], profileRevision: String = "",
        missingDependencies: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.role = role
        self.aliases = aliases
        self.accent = accent
        self.favourite = favourite
        self.available = available
        self.demo = demo
        self.capabilities = capabilities
        self.profileRevision = profileRevision
        self.missingDependencies = missingDependencies
    }

    /// Initials stand in for artwork until replaceable art is added.
    public var initials: String {
        let words = displayName.split(separator: " ").filter { $0.lowercased() != "the" }
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }
}

public struct AgentList: Codable, Sendable {
    public var workspaceId: String
    public var profileRevision: String
    public var demo: Bool
    public var agents: [AgentDTO]
    public var warnings: [String]
}

public struct AskBody: Codable, Equatable, Sendable {
    public var text: String
    public var selectedAgent: String
    public var transcriptRevision: Int
    public var addresseeConfirmed: Bool

    public init(text: String, selectedAgent: String, transcriptRevision: Int, addresseeConfirmed: Bool = false) {
        self.text = text
        self.selectedAgent = selectedAgent
        self.transcriptRevision = transcriptRevision
        self.addresseeConfirmed = addresseeConfirmed
    }
}

public struct DeleteResult: Codable, Sendable {
    public var id: String
    public var state: String
    public var processingStarted: Bool
}

public struct PairResult: Codable, Sendable {
    public var deviceId: String
    public var token: String
}

public enum JSON {
    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys]
        return e
    }
}
