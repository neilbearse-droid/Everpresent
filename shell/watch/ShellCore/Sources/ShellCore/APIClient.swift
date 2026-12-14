import Foundation

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

/// The network edge. The watch app supplies a URLSession implementation that
/// validates TLS normally; tests supply a scripted one.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// Thrown by transports when the Mac can't be reached (offline, asleep, DNS,
/// timeout). Distinct from an HTTP error the Mac returned.
public struct TransportUnreachable: Error, Equatable {
    public init() {}
}

public enum APIError: Error, Equatable {
    case unreachable
    case unauthorized
    case server(status: Int, ServerError)
    case decoding

    public var serverError: ServerError? {
        if case let .server(_, e) = self { return e }
        return nil
    }

    public var userMessage: String {
        switch self {
        case .unreachable: return "Saved on watch. Mac unavailable."
        case .unauthorized: return "This watch isn't paired. Pair it from the Mac."
        case let .server(_, e): return e.message
        case .decoding: return "The Mac sent something unexpected. Try again."
        }
    }
}

public struct APIClient: Sendable {
    public let transport: HTTPTransport
    public var token: String?

    public init(transport: HTTPTransport, token: String?) {
        self.transport = transport
        self.token = token
    }

    private func headers(_ extra: [String: String] = [:]) -> [String: String] {
        var h = extra
        if let token { h["Authorization"] = "Bearer \(token)" }
        return h
    }

    private func call<T: Decodable>(_ req: HTTPRequest, as: T.Type) async throws -> T {
        let resp: HTTPResponse
        do {
            resp = try await transport.send(req)
        } catch {
            throw APIError.unreachable
        }
        guard (200..<300).contains(resp.status) else {
            let env = try? JSON.decoder.decode(ErrorEnvelope.self, from: resp.body)
            // A bad pairing code is a 401 too, but it isn't "unpaired".
            if resp.status == 401 && (env == nil || env?.error.code == "unauthorized") {
                throw APIError.unauthorized
            }
            if let env { throw APIError.server(status: resp.status, env.error) }
            throw APIError.server(
                status: resp.status,
                ServerError(code: "http_\(resp.status)", message: "The Mac returned an error. Try again.", retryable: resp.status >= 500)
            )
        }
        do {
            return try JSON.decoder.decode(T.self, from: resp.body)
        } catch {
            throw APIError.decoding
        }
    }

    public func pair(code: String, deviceName: String) async throws -> PairResult {
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "device_name": deviceName])
        let req = HTTPRequest(method: "POST", path: "/v1/pair", headers: ["Content-Type": "application/json"], body: body)
        return try await call(req, as: PairResult.self)
    }

    public func agents(workspace: String?) async throws -> AgentList {
        var h: [String: String] = [:]
        if let workspace { h["X-Shell-Workspace"] = workspace }
        return try await call(HTTPRequest(method: "GET", path: "/v1/agents", headers: headers(h)), as: AgentList.self)
    }

    public func uploadRequest(for job: LocalJob, audio: Data?) -> HTTPRequest {
        var h = ["Content-Type": job.contentType, "X-Shell-Agent": job.selectedAgent]
        if let t = job.threadId { h["X-Shell-Thread"] = t }
        if let w = job.workspaceId { h["X-Shell-Workspace"] = w }
        if job.incomplete { h["X-Shell-Incomplete"] = "1" }
        return HTTPRequest(method: "PUT", path: "/v1/jobs/\(job.id.uuidString.lowercased())/audio", headers: headers(h), body: audio)
    }

    public func putAudio(_ job: LocalJob, audio: Data) async throws -> JobDTO {
        try await call(uploadRequest(for: job, audio: audio), as: JobDTO.self)
    }

    public func job(_ id: UUID) async throws -> JobDTO {
        try await call(HTTPRequest(method: "GET", path: "/v1/jobs/\(id.uuidString.lowercased())", headers: headers()), as: JobDTO.self)
    }

    public func jobs(cursor: String?, limit: Int = 20) async throws -> JobList {
        var q = ["limit": String(limit)]
        if let cursor { q["cursor"] = cursor }
        return try await call(HTTPRequest(method: "GET", path: "/v1/jobs", query: q, headers: headers()), as: JobList.self)
    }

    public func ask(_ id: UUID, body: AskBody, key: String) async throws -> JobDTO {
        let data = try JSON.encoder.encode(body)
        let req = HTTPRequest(
            method: "POST", path: "/v1/jobs/\(id.uuidString.lowercased())/ask",
            headers: headers(["Content-Type": "application/json", "Idempotency-Key": key]), body: data
        )
        return try await call(req, as: JobDTO.self)
    }

    public func retry(_ id: UUID, key: String) async throws -> JobDTO {
        let req = HTTPRequest(
            method: "POST", path: "/v1/jobs/\(id.uuidString.lowercased())/retry",
            headers: headers(["Idempotency-Key": key])
        )
        return try await call(req, as: JobDTO.self)
    }

    public func delete(_ id: String) async throws -> DeleteResult {
        try await call(HTTPRequest(method: "DELETE", path: "/v1/jobs/\(id)", headers: headers()), as: DeleteResult.self)
    }

    public func clearHistory() async throws {
        struct Cleared: Decodable { var cleared: Int }
        _ = try await call(HTTPRequest(method: "POST", path: "/v1/history/clear", headers: headers()), as: Cleared.self)
    }
}
