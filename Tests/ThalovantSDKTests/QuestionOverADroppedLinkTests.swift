import Foundation
import XCTest

@testable import ThalovantSDK

/// A question asked while the link to the hub is down. The hub is the
/// in-memory v3 Noise hub: its connection is really cut, and a redial is
/// really turned away until the hub is back.
final class QuestionOverADroppedLinkTests: XCTestCase {

    private func hub() -> MemoryHub {
        let hub = MemoryHub()
        hub.answersQuestions = true
        return hub
    }

    private func client(_ hub: MemoryHub) throws -> ThalovantClient {
        let transport = try hub.transport(store: MemoryNoiseStore())
        return ThalovantClient(
            identity: transport.identity, transport: transport, replySettle: 0.05, emptyReplyWait: 1)
    }

    /// Turn redials away and cut the connection, and wait for the client to know.
    private func goAway(_ hub: MemoryHub, _ client: ThalovantClient) async throws {
        hub.upgradeStatus = 503
        await hub.cut()
        try await eventually { !client.transport.connected }
    }

    private func comeBack(_ hub: MemoryHub, after seconds: Double) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            hub.upgradeStatus = nil
        }
    }

    private func assertFails(
        _ operation: () async throws -> ThalovantReply, file: StaticString = #filePath, line: UInt = #line
    ) async -> TimeInterval {
        let started = questionClock()
        do {
            let reply = try await operation()
            XCTFail("expected a failure, got \(reply.text)", file: file, line: line)
        } catch {}
        return questionClock() - started
    }

    func testAQuestionAskedWhileTheLinkIsDownIsAnsweredWhenItIsBack() async throws {
        let hub = hub()
        let client = try client(hub)
        let first = try await client.ask("one", timeout: 25)
        XCTAssertEqual(first.text, "You said one")
        try await goAway(hub, client)
        let back = comeBack(hub, after: 1.5)
        let reply = try await client.ask("éteins la lumière de Zoé", timeout: 25)
        XCTAssertEqual(reply.text, "You said éteins la lumière de Zoé")
        XCTAssertEqual(hub.questions, ["one", "éteins la lumière de Zoé"])
        await back.value
        await client.close()
    }

    func testAQuestionWhoseLinkDiesBeforeItsFirstByteIsSentOnce() async throws {
        let hub = hub()
        let inner = try hub.transport(store: MemoryNoiseStore())
        let transport = DiesBeforeTheFirstByte(inner: inner, hub: hub)
        let client = ThalovantClient(
            identity: inner.identity, transport: transport, replySettle: 0.05, emptyReplyWait: 1)
        let first = try await client.ask("one", timeout: 25)
        XCTAssertEqual(first.text, "You said one")
        transport.armed = true
        let reply = try await client.ask("two", timeout: 25)
        XCTAssertEqual(reply.text, "You said two")
        XCTAssertFalse(transport.armed, "the link was never cut")
        XCTAssertEqual(hub.questions, ["one", "two"])
        await client.close()
    }

    func testAQuestionTheHubReceivedIsNeverSentAgain() async throws {
        let hub = hub()
        let client = try client(hub)
        _ = try await client.ask("one", timeout: 25)
        hub.cutOn = ThalovantEvents.recognizerLoopUtterance
        _ = await assertFails { try await client.ask("set a timer", timeout: 4) }
        hub.cutOn = nil
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(hub.questions, ["one", "set a timer"])
        await client.close()
    }

    func testALinkThatStaysAwayFailsInTheWindowAndNothingGoesLate() async throws {
        let hub = hub()
        let client = try client(hub)
        _ = try await client.ask("one", timeout: 25)
        try await goAway(hub, client)
        var took = await assertFails { try await client.ask("too late", timeout: 30) }
        XCTAssertGreaterThan(took, 3, "it did not wait for the link")
        XCTAssertLessThan(took, 8)
        took = await assertFails { try await client.ask("too late again", timeout: 30) }
        XCTAssertLessThan(took, 2.5, "a link given up on is not waited for twice")
        hub.upgradeStatus = nil
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(hub.questions, ["one"])
        // A link that comes up again earns the wait again.
        let four = try await client.ask("four", timeout: 25)
        XCTAssertEqual(four.text, "You said four")
        try await goAway(hub, client)
        let back = comeBack(hub, after: 1.5)
        let five = try await client.ask("five", timeout: 25)
        XCTAssertEqual(five.text, "You said five")
        await back.value
        await client.close()
    }

    func testAHubThatWasNeverThereIsSaidAtOnce() async throws {
        let hub = hub()
        hub.upgradeStatus = 503
        let client = try client(hub)
        let took = await assertFails { try await client.ask("anyone", timeout: 30) }
        XCTAssertLessThan(took, 2.5)
        await client.close()
    }

    func testTheCallersTimeoutEndsTheWait() async throws {
        let hub = hub()
        let client = try client(hub)
        _ = try await client.ask("one", timeout: 25)
        try await goAway(hub, client)
        let took = await assertFails { try await client.ask("short", timeout: 1) }
        XCTAssertLessThan(took, 2.5)
        hub.upgradeStatus = nil
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(hub.questions, ["one"])
        await client.close()
    }

    func testClosingTheClientEndsTheWait() async throws {
        let hub = hub()
        let client = try client(hub)
        _ = try await client.ask("one", timeout: 25)
        try await goAway(hub, client)
        let closing = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await client.close()
        }
        let took = await assertFails { try await client.ask("never mind", timeout: 30) }
        XCTAssertLessThan(took, 3)
        await closing.value
        hub.upgradeStatus = nil
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(hub.questions, ["one"])
    }

    func testASessionWaitsForItsLinkToComeBack() async throws {
        let hub = hub()
        let store = MemoryNoiseStore()
        let session = HubSession(
            connect: {
                let transport = try hub.transport(store: store)
                let client = ThalovantClient(
                    identity: transport.identity, transport: transport, replySettle: 0.05,
                    emptyReplyWait: 1)
                try await client.connect()
                return client
            }, warm: false)
        let first = try await session.ask("one", timeout: 25)
        XCTAssertEqual(first.text, "You said one")
        hub.upgradeStatus = 503
        await hub.cut()
        try await eventually { !session.connected }
        let back = comeBack(hub, after: 1.5)
        let reply = try await session.ask("two", timeout: 25)
        XCTAssertEqual(reply.text, "You said two")
        XCTAssertEqual(hub.questions, ["one", "two"])
        await back.value
        await session.close()
    }

    func testARedialThatHangsDoesNotOutlastTheWindow() async throws {
        let hub = hub()
        let store = MemoryNoiseStore()
        let dials = Dials()
        let session = HubSession(
            connect: {
                switch dials.next() {
                case 1:
                    let transport = try hub.transport(store: store)
                    let client = ThalovantClient(
                        identity: transport.identity, transport: transport, replySettle: 0.05,
                        emptyReplyWait: 1)
                    try await client.connect()
                    return client
                case 2:
                    throw ThalovantConnectionError("Could not reach the hub.")
                default:
                    try await Task.sleep(nanoseconds: 120_000_000_000)
                    throw ThalovantConnectionError("Could not reach the hub.")
                }
            }, warm: false)
        _ = try await session.ask("one", timeout: 25)
        hub.upgradeStatus = 503
        await hub.cut()
        try await eventually { !session.connected }
        let took = await assertFails { try await session.ask("stuck", timeout: 30) }
        XCTAssertLessThan(took, 8)
        XCTAssertEqual(hub.questions, ["one"])
        await session.close()
    }

    func testTheLastLookIsLateInTheWindow() {
        var wait = QuestionWait(deadline: 1000, now: 0)
        var now: TimeInterval = 0
        var last: TimeInterval = 0
        while let pause = wait.nextPause(now: now) {
            now += pause
            last = now
        }
        XCTAssertEqual(last, 5.75, accuracy: 0.02)
        XCTAssertTrue(wait.whole)
        XCTAssertFalse(QuestionWait(deadline: 1, now: 0).whole)
    }

    private final class Dials: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int {
            lock.locked {
                count += 1
                return count
            }
        }
    }
}

/// A real transport whose connection is cut between the client finding its
/// link ready and the first byte of the next utterance.
private final class DiesBeforeTheFirstByte: HiveMindBusTransport, @unchecked Sendable {
    private let inner: HiveMindWSSTransport
    private let hub: MemoryHub
    private let lock = NSLock()
    private var arm = false
    var armed: Bool {
        get { lock.locked { arm } }
        set { lock.locked { arm = newValue } }
    }

    init(inner: HiveMindWSSTransport, hub: MemoryHub) {
        self.inner = inner
        self.hub = hub
    }

    var connected: Bool { inner.connected }
    var handshakeComplete: Bool { inner.handshakeComplete }
    var connectionInfo: ThalovantConnectionInfo { inner.connectionInfo }
    var lifetime: LinkLifetime? { inner.lifetime }
    func connect(timeout: TimeInterval) async throws { try await inner.connect(timeout: timeout) }
    func disconnect() async { await inner.disconnect() }
    func addBusHandler(_ handler: @escaping (JSONObject) -> Void) -> UUID { inner.addBusHandler(handler) }
    func removeBusHandler(_ id: UUID) { inner.removeBusHandler(id) }

    func emitBus(type: String, data: JSONObject, context: JSONObject) async throws {
        if armed {
            armed = false
            await hub.cut()
            try await eventually { !self.inner.connected }
        }
        try await inner.emitBus(type: type, data: data, context: context)
    }
}
