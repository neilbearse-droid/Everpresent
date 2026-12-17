import Foundation
import XCTest
@testable import ShellCore

final class ContractDecodingTests: XCTestCase {
    func testDecodesEveryServiceFixture() throws {
        let ready = try JSON.decoder.decode(JobDTO.self, from: apiFixture("job_ready"))
        XCTAssertEqual(ready.state, .ready)
        XCTAssertEqual(ready.assignedAgent, "donatello")
        XCTAssertEqual(ready.dataGaps, ["No account data connected"])
        XCTAssertTrue(ready.isMock)
        XCTAssertEqual(ready.actionStatus, "advice_only")

        XCTAssertNil(ready.progress)  // older services don't send it

        var working = try JSONSerialization.jsonObject(with: apiFixture("job_ready")) as! [String: Any]
        working["state"] = "working"
        working["progress"] = "Checking Asana"
        let live = try JSON.decoder.decode(JobDTO.self, from: JSONSerialization.data(withJSONObject: working))
        XCTAssertEqual(live.progress, "Checking Asana")

        let failed = try JSON.decoder.decode(JobDTO.self, from: apiFixture("job_failed_silence"))
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.error?.code, "silence")
        XCTAssertFalse(failed.error!.message.isEmpty)

        let agents = try JSON.decoder.decode(AgentList.self, from: apiFixture("agents"))
        XCTAssertEqual(agents.agents.first?.id, "splinter")
        XCTAssertTrue(agents.demo)
        let karai = agents.agents.first { $0.id == "karai" }!
        XCTAssertFalse(karai.available)
        XCTAssertEqual(karai.missingDependencies, ["KARAI.md"])

        let conflict = try JSON.decoder.decode(ErrorEnvelope.self, from: apiFixture("error_addressee_conflict"))
        XCTAssertEqual(conflict.error.addressee, "donatello")

        let page = try JSON.decoder.decode(JobList.self, from: apiFixture("jobs_page"))
        XCTAssertEqual(page.items.count, 2)
        XCTAssertNotNil(page.nextCursor)

        for name in ["job_received", "job_review", "job_queued"] {
            XCTAssertNoThrow(try JSON.decoder.decode(JobDTO.self, from: apiFixture(name)), name)
        }
        let del = try JSON.decoder.decode(DeleteResult.self, from: apiFixture("delete"))
        XCTAssertFalse(del.processingStarted)
    }

    func testAskBodyUsesSnakeCase() throws {
        let data = try JSON.encoder.encode(AskBody(text: "Don’t combine them", selectedAgent: "donatello", transcriptRevision: 1))
        let s = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(s.contains("\"selected_agent\":\"donatello\""))
        XCTAssertTrue(s.contains("\"transcript_revision\":1"))
        XCTAssertTrue(s.contains("Don’t"))
    }

    func testUploadRequestHeaders() {
        let api = APIClient(transport: FakeMac(), token: "shl_x")
        var job = LocalJob(selectedAgent: "donatello", threadId: "t-1", workspaceId: "synthetic", audioFile: "a.m4a",
                           contentType: "audio/mp4", incomplete: true, durationSeconds: 3, now: Date())
        job.phase = .unsent
        let r = api.uploadRequest(for: job, audio: Data([1]))
        XCTAssertEqual(r.method, "PUT")
        XCTAssertEqual(r.path, "/v1/jobs/\(job.id.uuidString.lowercased())/audio")
        XCTAssertEqual(r.headers["Authorization"], "Bearer shl_x")
        XCTAssertEqual(r.headers["X-Shell-Agent"], "donatello")
        XCTAssertEqual(r.headers["X-Shell-Thread"], "t-1")
        XCTAssertEqual(r.headers["X-Shell-Incomplete"], "1")
        XCTAssertEqual(r.headers["Content-Type"], "audio/mp4")
    }
}

final class PairingErrorTests: XCTestCase {
    struct Fixed: HTTPTransport {
        let status: Int
        let body: String
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { HTTPResponse(status: status, body: Data(body.utf8)) }
    }

    func testBadPairingCodeIsNotReportedAsUnpaired() async {
        let api = APIClient(transport: Fixed(status: 401, body: #"{"error":{"code":"pairing_invalid","message":"That code isn't valid. Check it on the Mac.","retryable":false}}"#), token: nil)
        do {
            _ = try await api.pair(code: "WRONG", deviceName: "w")
            XCTFail("expected error")
        } catch let e as APIError {
            XCTAssertEqual(e.userMessage, "That code isn't valid. Check it on the Mac.")
        } catch { XCTFail("\(error)") }
    }

    func testRevokedTokenIsUnauthorized() async {
        let api = APIClient(transport: Fixed(status: 401, body: #"{"error":{"code":"unauthorized","message":"x","retryable":false}}"#), token: "t")
        do {
            _ = try await api.jobs(cursor: nil)
            XCTFail("expected error")
        } catch let e as APIError {
            XCTAssertEqual(e, .unauthorized)
        } catch { XCTFail("\(error)") }
    }
}

final class CoordinatorTests: XCTestCase {
    var dir: URL!
    var mac: FakeMac!
    var clock: Clock!
    var coord: JobCoordinator!

    override func setUp() {
        dir = tempDir()
        mac = FakeMac()
        clock = Clock()
        coord = makeCoordinator()
    }

    func makeCoordinator() -> JobCoordinator {
        let c = clock!
        return JobCoordinator(store: try! JobStore(directory: dir.appendingPathComponent("store")),
                              api: APIClient(transport: mac, token: "t"), clock: { c.now })
    }

    func record(agent: String = "donatello") throws -> LocalJob {
        try coord.saveRecording(file: makeClip(in: dir), agent: agent, threadId: nil, workspaceId: nil, incomplete: false, duration: 3)
    }

    func testRecordingIsSavedBeforeTransfer() throws {
        let j = try record()
        XCTAssertEqual(j.phase, .unsent)
        XCTAssertEqual(mac.requests.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: coord.store.audioURL(for: j)!.path))
        XCTAssertEqual(j.status, .unsent)
    }

    func testOfflineRecordingSurvivesRelaunchAndRetrySendsItOnce() async throws {
        mac.online = false
        let j = try record()
        let after = try await coord.upload(j.id)
        XCTAssertEqual(after?.phase, .unsent)
        XCTAssertEqual(after?.notice, "Saved on watch. Mac unavailable.")
        XCTAssertEqual(after?.stepLabel, "Saved on watch. Mac unavailable.")

        // Relaunch: a fresh store reads the same files.
        coord = makeCoordinator()
        let restored = coord.store.job(j.id)
        XCTAssertEqual(restored?.phase, .unsent)
        XCTAssertNotNil(coord.store.audioURL(for: restored!))

        mac.online = true
        let sent = try await coord.retry(j.id)
        XCTAssertEqual(sent?.phase, .server)
        XCTAssertEqual(mac.created.count, 1)
        _ = try await coord.retry(j.id)  // second tap: nothing new is created
        XCTAssertEqual(mac.created.count, 1)
    }

    func testLostAcknowledgementDoesNotDuplicate() async throws {
        let j = try record()
        mac.dropNextResponse = true  // Mac stores it, the reply is lost
        let after = try await coord.upload(j.id)
        XCTAssertEqual(after?.phase, .unsent)
        _ = try await coord.upload(j.id)
        XCTAssertEqual(mac.putCount, 2)
        XCTAssertEqual(mac.created.count, 1)  // same ID, same bytes: one job
        XCTAssertEqual(coord.store.job(j.id)?.phase, .server)
    }

    func testReviewAskAnswerAndAudioCleanup() async throws {
        let j = try record()
        _ = try await coord.upload(j.id)
        let reviewed = try await coord.refresh(j.id)
        XCTAssertEqual(reviewed?.status, .awaitingReview)
        XCTAssertNil(reviewed?.audioFile, "watch audio goes once a transcript exists")

        try coord.saveDraft(j.id, text: "Donnie, three checks. Don’t touch bids.")
        XCTAssertEqual(coord.store.job(j.id)?.transcriptForReview, "Donnie, three checks. Don’t touch bids.")
        let outcome = try await coord.ask(j.id, text: "Donnie, three checks. Don’t touch bids.", agent: "donatello")
        guard case let .accepted(asked) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertNil(asked.draftText)
        XCTAssertEqual(asked.status, .working)
        let body = try JSON.decoder.decode(AskBody.self, from: mac.askRequests[0].body!)
        XCTAssertEqual(body.text, "Donnie, three checks. Don’t touch bids.")

        let answered = try await coord.refresh(j.id)
        XCTAssertEqual(answered?.status, .unread)
        XCTAssertEqual(answered?.displayAgent, "donatello")
        try coord.markRead(j.id)
        XCTAssertEqual(coord.store.job(j.id)?.status, .answered)
    }

    func testOfflineAskResendsWithTheSameKey() async throws {
        let j = try record()
        _ = try await coord.upload(j.id)
        _ = try await coord.refresh(j.id)
        mac.online = false
        let outcome = try await coord.ask(j.id, text: "hi", agent: "donatello")
        guard case .savedOffline = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(coord.store.job(j.id)?.status, .unsent)

        mac.online = true
        coord = makeCoordinator()  // relaunch before the Mac comes back
        try await coord.reconcile()
        let keys = mac.askRequests.compactMap { $0.headers["Idempotency-Key"] }
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(Set(keys).count, 1, "the resend reuses the original key")
        XCTAssertNil(coord.store.job(j.id)?.pendingAsk)
    }

    func testAddresseeConflictAsksForClarification() async throws {
        mac.conflictAddressee = "donatello"
        let j = try record(agent: "leonardo")
        _ = try await coord.upload(j.id)
        _ = try await coord.refresh(j.id)
        let first = try await coord.ask(j.id, text: "Donnie, check GA4", agent: "leonardo")
        XCTAssertEqual(first, .needsClarification(addressee: "donatello"))
        let second = try await coord.ask(j.id, text: "Donnie, check GA4", agent: "leonardo", addresseeConfirmed: true)
        guard case .accepted = second else { return XCTFail("\(second)") }
    }

    func testDiscardOfflineIsQueuedAndFlushedLater() async throws {
        let j = try record()
        _ = try await coord.upload(j.id)
        mac.online = false
        _ = try await coord.discard(j.id)
        XCTAssertNil(coord.store.job(j.id), "local removal is immediate")
        XCTAssertEqual(coord.store.pendingDeletes, [j.id.uuidString.lowercased()])
        mac.online = true
        try await coord.flushPending()
        XCTAssertEqual(mac.deleted, [j.id.uuidString.lowercased()])
        XCTAssertTrue(coord.store.pendingDeletes.isEmpty)
    }

    func testDiscardBeforeUploadNeverTouchesTheMac() async throws {
        let j = try record()
        let url = coord.store.audioURL(for: j)!
        _ = try await coord.discard(j.id)
        XCTAssertEqual(mac.requests.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testClearHistoryRemovesEverythingLocallyAtOnce() async throws {
        _ = try record()
        _ = try record()
        mac.online = false
        try await coord.clearHistory()
        XCTAssertTrue(coord.store.inbox().isEmpty)
        XCTAssertTrue(coord.store.pendingClearHistory)
        mac.online = true
        try await coord.flushPending()
        XCTAssertEqual(mac.clears, 1)
        XCTAssertFalse(coord.store.pendingClearHistory)
    }

    func testUnsentAudioExpiresAfter24Hours() async throws {
        let j = try record()
        let url = coord.store.audioURL(for: j)!
        clock.now = clock.now.addingTimeInterval(25 * 3600)
        try coord.expire()
        XCTAssertEqual(coord.store.job(j.id)?.status, .expired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testInterruptedUploadIsUnsentAfterRelaunch() async throws {
        let j = try record()
        try coord.store.update(j.id) { $0.phase = .uploading }
        mac.online = false
        coord = makeCoordinator()
        try await coord.reconcile()
        XCTAssertEqual(coord.store.job(j.id)?.phase, .unsent)
    }

    func testPollStopsWhenSettledWithoutRealSleeping() async throws {
        let j = try record()
        _ = try await coord.upload(j.id)
        let settled = try await coord.poll(j.id, sleep: { _ in })
        XCTAssertEqual(settled?.server?.state, .review)
    }

    func testRefusedUploadIsFailedNotRetriedForever() async throws {
        let j = try record()
        mac.created[j.id.uuidString.lowercased()] = Data([9])  // ID already used with other bytes
        let after = try await coord.upload(j.id)
        XCTAssertEqual(after?.status, .failed)
        XCTAssertEqual(after?.localError?.code, "id_conflict")
    }

    func testInboxIsNewestFirst() throws {
        let a = try record()
        clock.now = clock.now.addingTimeInterval(60)
        let b = try record()
        XCTAssertEqual(coord.store.inbox().map(\.id), [b.id, a.id])
    }
}

final class PolicyTests: XCTestCase {
    let agents = [
        AgentDTO(id: "splinter", displayName: "Splinter", favourite: true),
        AgentDTO(id: "leonardo", displayName: "Leonardo"),
        AgentDTO(id: "donatello", displayName: "Donatello", favourite: true),
        AgentDTO(id: "karai", displayName: "Karai", available: false),
        AgentDTO(id: "ancient_one", displayName: "The Ancient One"),
    ]

    func testSplinterIsDefaultAndOneCrownStepPicksDonatello() {
        var r = Roster(agents: agents)
        XCTAssertEqual(r.selectedID, "splinter")
        r.step(1)
        XCTAssertEqual(r.selectedID, "donatello")
        r.step(5)
        XCTAssertEqual(r.selectedID, "donatello", "clamps at the end")
        r.step(-9)
        XCTAssertEqual(r.selectedID, "splinter")
    }

    func testFullListPutsFavouritesFirst() {
        var r = Roster(agents: agents)
        XCTAssertEqual(r.ordered.map(\.id), ["splinter", "donatello", "leonardo", "karai", "ancient_one"])
        r.select("leonardo")
        XCTAssertEqual(r.quick.map(\.id), ["splinter", "donatello", "leonardo"])
        r.update(agents: Array(agents.prefix(2)))
        XCTAssertEqual(r.selectedID, "leonardo")
        r.update(agents: [agents[0]])
        XCTAssertEqual(r.selectedID, "splinter")
    }

    func testInitials() {
        XCTAssertEqual(agents[4].initials, "AO")
        XCTAssertEqual(agents[0].initials, "S")
    }

    func testRecordingLimits() {
        let p = RecordingPolicy()
        XCTAssertEqual(p.evaluate(elapsed: 79.9), .ok)
        XCTAssertEqual(p.evaluate(elapsed: 80), .warn)
        XCTAssertEqual(p.remainingLabel(elapsed: 85.2), "Stops in 5 s")
        XCTAssertEqual(p.evaluate(elapsed: 90), .stop)
    }

    func testBackoff() {
        var b = Backoff()
        XCTAssertEqual((0..<6).map { _ in b.next() }, [1, 2, 4, 8, 10, 10])
    }

    func testHex() {
        let c = rgb(fromHex: "#A855F7")!
        XCTAssertEqual(c.0, 168.0 / 255, accuracy: 0.001)
        XCTAssertNil(rgb(fromHex: "purple"))
    }

    func testStatusLabelsAreText() {
        for s in InboxStatus.allCases { XCTAssertFalse(s.label.isEmpty) }
    }
}

final class ServiceAddressTests: XCTestCase {
    func testBareTailscaleHostGetsHTTPS() {
        XCTAssertEqual(
            ServiceAddress.parse("  neils-mac.tail1234.ts.net/ ")?.absoluteString,
            "https://neils-mac.tail1234.ts.net")
    }

    func testFullAddressWithPortIsKept() {
        XCTAssertEqual(
            ServiceAddress.parse("https://shell.example.net:8443")?.absoluteString,
            "https://shell.example.net:8443")
    }

    func testInsecureOrBrokenAddressesAreRefused() {
        for bad in ["", "https://", "http://neils-mac.tail1234.ts.net", "neils mac", "localhost",
                    "https://mac.ts.net/v1", "ftp://mac.ts.net"] {
            XCTAssertNil(ServiceAddress.parse(bad), bad)
        }
    }
}

final class PollScheduleTests: XCTestCase {
    func testEverySecondWhileAnswersUsuallyLandThenSlower() {
        let s = PollSchedule()
        XCTAssertEqual(s.interval(after: 0), 1)
        XCTAssertEqual(s.interval(after: 29), 1)
        XCTAssertEqual(s.interval(after: 30), 2)
        XCTAssertEqual(s.interval(after: 90), 5)
        // Within the 120-second budget: 30 checks, then 30, then 6.
        var waited: TimeInterval = 0, checks = 0
        while waited < 120 { waited += s.interval(after: waited); checks += 1 }
        XCTAssertEqual(checks, 66)
    }
}
