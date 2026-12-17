import Foundation
@testable import ShellCore

/// shell/fixtures, located from this source file so it works under SwiftPM and Xcode.
let fixturesDir: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("fixtures")

func apiFixture(_ name: String) throws -> Data {
    try Data(contentsOf: fixturesDir.appendingPathComponent("api/\(name).json"))
}

func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("shellcore-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A tiny in-memory stand-in for the Mac, following the same contract rules
/// as the service: same ID and bytes returns the existing job, idempotent Ask.
final class FakeMac: HTTPTransport, @unchecked Sendable {
    var online = true
    /// Accept the request on the "server" but lose the response.
    var dropNextResponse = false
    var requests: [HTTPRequest] = []
    var created: [String: Data] = [:]
    var states: [String: ServerState] = [:]
    var askKeys: [String: String] = [:]
    var deleted: [String] = []
    var conflictAddressee: String?
    var clears = 0
    private let lock = NSLock()

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        guard online else { throw TransportUnreachable() }
        let response = try handle(request)
        if dropNextResponse {
            dropNextResponse = false
            throw TransportUnreachable()
        }
        return response
    }

    var putCount: Int { requests.filter { $0.method == "PUT" }.count }
    var askRequests: [HTTPRequest] { requests.filter { $0.path.hasSuffix("/ask") } }

    private func job(_ id: String, _ state: ServerState) throws -> HTTPResponse {
        var dto = try JSON.decoder.decode(JobDTO.self, from: apiFixture(state == .ready ? "job_ready" : "job_review"))
        dto.id = id
        dto.state = state
        if state != .ready { dto.summary = nil; dto.details = nil }
        return HTTPResponse(status: state == .queued || state == .received ? 202 : 200, body: try JSON.encoder.encode(dto))
    }

    private func error(_ status: Int, _ code: String, addressee: String? = nil) throws -> HTTPResponse {
        let e = ErrorEnvelope(error: ServerError(code: code, message: "msg \(code)", retryable: false, addressee: addressee))
        return HTTPResponse(status: status, body: try JSON.encoder.encode(e))
    }

    private func handle(_ r: HTTPRequest) throws -> HTTPResponse {
        let parts = r.path.split(separator: "/").map(String.init)  // v1 jobs {id} audio
        switch (r.method, parts.count) {
        case ("PUT", 4):
            let id = parts[2]
            if let existing = created[id] {
                if existing != r.body { return try error(409, "id_conflict") }
                return try job(id, states[id] ?? .review)
            }
            created[id] = r.body
            states[id] = .review  // transcribes instantly
            return try job(id, .received)
        case ("GET", 3) where parts[1] == "jobs":
            guard let s = states[parts[2]] else { return try error(404, "not_found") }
            return try job(parts[2], s)
        case ("POST", 4) where parts[3] == "ask":
            let id = parts[2]
            let key = r.headers["Idempotency-Key"] ?? ""
            if let k = askKeys[id] {
                return k == key ? try job(id, states[id]!) : try error(409, "already_asked")
            }
            if let who = conflictAddressee {
                let body = try JSON.decoder.decode(AskBody.self, from: r.body!)
                if !body.addresseeConfirmed && body.selectedAgent != who { return try error(409, "addressee_conflict", addressee: who) }
            }
            askKeys[id] = key
            states[id] = .ready
            return try job(id, .queued)
        case ("DELETE", 3):
            deleted.append(parts[2])
            states[parts[2]] = .cancelled
            let d = #"{"id":"\#(parts[2])","state":"cancelled","processing_started":false}"#
            return HTTPResponse(status: 200, body: Data(d.utf8))
        case ("GET", 2):
            return HTTPResponse(status: 200, body: Data(#"{"items":[],"next_cursor":null}"#.utf8))
        case ("POST", 3) where parts[2] == "clear":
            clears += 1
            return HTTPResponse(status: 200, body: Data(#"{"cleared":0}"#.utf8))
        default:
            return try error(404, "not_found")
        }
    }
}

func makeClip(in dir: URL, bytes: Int = 2048) -> URL {
    let url = dir.appendingPathComponent("rec-\(UUID().uuidString).m4a")
    try! Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
    return url
}

final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_797_000_000)
}
