import Foundation
import XCTest

@testable import ThalovantSDK

/// A send that returns means the hub holds the session, over the real transport
/// against the in-memory hub.
///
/// The hub refuses the way a real network shows it: it reads the client's HELLO
/// and the message, answers nothing, and only then closes. One that closes at
/// once wins the race against the write, and hides the fault.
final class SentMeansAcceptedTests: XCTestCase {
    private typealias Send = (name: String, run: @Sendable (ThalovantClient) async throws -> Void)

    private static let request = ThalovantEvent(name: "hub.asks", data: [:], context: ["request_id": "r-1", "source": "hub"])

    private static let sends: [Send] = [
        ("emit", { try await $0.emit("my.app.event") }),
        ("emit of an utterance", { try await $0.emit(ThalovantEvents.recognizerLoopUtterance, data: utterancePayload(text: "bonjour", lang: "fr-ca")) }),
        ("reply", { try await $0.reply(to: request, type: "my.app.answer") }),
        ("sendUtterance", { try await $0.sendUtterance("bonjour") }),
        ("sendAction", { try await $0.sendAction("lights.on") }),
        ("sendCode", { try await $0.sendCode("4821") }),
        ("propagate", { try await $0.propagate("my.app.event") }),
        ("escalate", { try await $0.escalate("my.app.event") }),
        ("broadcast", { try await $0.broadcast("my.app.event") }),
        ("conversation emit", { try await $0.conversation().emit("my.app.event") }),
        ("conversation sendUtterance", { try await $0.conversation().sendUtterance("bonjour") }),
        ("conversation sendAction", { try await $0.conversation().sendAction("lights.on") }),
        ("conversation sendCode", { try await $0.conversation().sendCode("4821") }),
        ("transport emitBus", { try await ($0.transport as! HiveMindWSSTransport).emitBus(type: "my.app.event", data: [:], context: [:]) }),
        ("transport send", { try await ($0.transport as! HiveMindWSSTransport).send(HiveWire.busMessage(type: "my.app.event", data: [:], context: [:])) }),
    ]

    private func client(_ hub: MemoryHub, _ store: MemoryNoiseStore = MemoryNoiseStore()) throws -> ThalovantClient {
        let transport = try hub.transport(store: store)
        return ThalovantClient(identity: transport.identity, transport: transport)
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// What `operation` threw, or nil when it returned.
    private func failure(_ operation: () async throws -> Void) async -> Error? {
        do { try await operation(); return nil } catch { return error }
    }

    private func assertKeyRejected(_ error: Error?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let error else { return XCTFail("\(what): returned as sent on a link the hub refused", file: file, line: line) }
        let refusal = error as? ThalovantConnectionError
        XCTAssertEqual(refusal?.kind, .refused, "\(what): \(error)", file: file, line: line)
        XCTAssertEqual(refusal?.clientKeyRejected, true, "\(what): \(error)", file: file, line: line)
    }

    /// A client whose key the hub has pinned, so that it connects with KK.
    private func pairedStore(_ hub: MemoryHub) async throws -> MemoryNoiseStore {
        let store = MemoryNoiseStore()
        let first = try client(hub, store)
        try await first.connect()
        try await eventually { hub.clientPinned }
        await first.close()
        return store
    }

    // MARK: Refused

    private func everySendIsRefused(_ code: Int) async throws {
        for send in Self.sends {
            let hub = MemoryHub()
            hub.refusal = MemoryHub.Refusal(code: code)
            let client = try client(hub)
            try await client.connect()
            assertKeyRejected(await failure { try await send.run(client) }, "\(send.name), close \(code)")
            await client.close()
        }
    }

    func testEverySendOnALinkTheHubRefusesThrowsTheRefusal1008() async throws { try await everySendIsRefused(1008) }
    func testEverySendOnALinkTheHubRefusesThrowsTheRefusalNoStatus() async throws { try await everySendIsRefused(1005) }

    func testASendOfARefusedKeyNamesTheRealCause() async throws {
        // The case that was reported: the hub has pinned another key.
        let hub = MemoryHub()
        _ = try await pairedStore(hub)
        let client = try client(hub)
        assertKeyRejected(await failure { try await client.emit("my.app.event") }, "another key than the pinned one")
        XCTAssertEqual(hub.received, [])
        await client.close()
    }

    func testHubSessionEmitAndReplyOnALinkTheHubRefuses() async throws {
        for code in [1008, 1005] {
            for reply in [false, true] {
                let hub = MemoryHub()
                hub.refusal = MemoryHub.Refusal(code: code)
                let make: @Sendable () async throws -> ThalovantClient = {
                    let transport = try hub.transport(store: MemoryNoiseStore())
                    let client = ThalovantClient(identity: transport.identity, transport: transport)
                    try await client.connect()
                    return client
                }
                let session = HubSession(connect: make, warm: false)
                let error = await failure {
                    if reply { try await session.reply(to: Self.request, type: "my.app.answer") }
                    else { try await session.emit("my.app.event") }
                }
                assertKeyRejected(error, "HubSession \(reply ? "reply" : "emit"), close \(code)")
                await session.close()
            }
        }
    }

    func testAHubThatClosesBeforeTheWriteIsStillTheRefusal() async throws {
        for code in [1008, 1005] {
            for lateMs in [0, 60] {
                let hub = MemoryHub()
                hub.refusal = MemoryHub.Refusal(code: code, reads: 0, codeLateMs: lateMs)
                let client = try client(hub)
                let error = await failure { try await client.emit("my.app.event") }
                assertKeyRejected(error, "closed before the write with \(code), learnt \(lateMs) ms late")
                await client.close()
            }
        }
    }

    func testACloseCodeLearntLateIsStillTheRefusal() async throws {
        let hub = MemoryHub()
        hub.refusal = MemoryHub.Refusal(code: 1008, codeLateMs: 60)
        let client = try client(hub)
        try await client.connect()
        assertKeyRejected(await failure { try await client.emit("my.app.event") }, "code learnt 60 ms late")
        await client.close()
    }

    func testAnyOtherCloseBeforeTheHubConfirmedIsAConnectionError() async throws {
        for code in [1011, 0] {
            let hub = MemoryHub()
            hub.refusal = MemoryHub.Refusal(code: code)
            let client = try client(hub)
            try await client.connect()
            let error = await failure { try await client.emit("my.app.event") }
            XCTAssertEqual((error as? ThalovantConnectionError)?.kind, .other, "\(code): \(String(describing: error))")
            await client.close()
        }
    }

    func testEachSendOnARefusedLinkDialsAgainAndSaysSoAgain() async throws {
        let hub = MemoryHub()
        hub.refusal = MemoryHub.Refusal(code: 1008)
        let client = try client(hub)
        assertKeyRejected(await failure { try await client.emit("my.app.first") }, "first")
        assertKeyRejected(await failure { try await client.emit("my.app.second") }, "second")
        XCTAssertEqual(hub.attempts, 2)
        await client.close()
    }

    func testAFailedDialThenARefusedLinkThenAFailedDialEachSayWhatTheyAre() async throws {
        let hub = MemoryHub()
        hub.upgradeStatus = 503
        let client = try client(hub)
        let down = await failure { try await client.emit("my.app.event") } as? ThalovantConnectionError
        XCTAssertEqual(down?.kind, .other)
        hub.upgradeStatus = nil
        hub.refusal = MemoryHub.Refusal(code: 1008)
        assertKeyRejected(await failure { try await client.emit("my.app.event") }, "after a failed dial")
        hub.upgradeStatus = 503
        let again = await failure { try await client.emit("my.app.event") } as? ThalovantConnectionError
        XCTAssertEqual(again?.kind, .other, "a dial that failed is not the refusal of the session before it")
        await client.close()
    }

    func testIntentsOnARefusedLinkSayTheRefusalNotATimeout() async throws {
        let hub = MemoryHub()
        hub.refusal = MemoryHub.Refusal(code: 1008)
        let client = try client(hub)
        try await client.connect()
        let error = await failure { _ = try await client.listIntents(options: ListIntentsOptions(timeout: 2)) }
        assertKeyRejected(error, "listIntents")
        await client.close()
    }

    // MARK: Kept

    func testTheFirstSendOnASilentLinkReturnsAfterTheWindowAndTheHubHasItOnce() async throws {
        let hub = MemoryHub()
        let client = try client(hub)
        try await client.connect()
        let since = try XCTUnwrap(client.transport.lifetime?.handshakeTime)
        let sending = Task { try await client.emit("my.app.event") }
        // On the wire at once: the wait comes after the write.
        try await eventually { hub.received == ["my.app.event"] }
        XCTAssertLessThan(now() - since, 0.7, "the message waited for the hub's verdict")
        try await sending.value
        XCTAssertGreaterThanOrEqual(now() - since, 0.75)
        // The next one adds no wait.
        let began = now()
        try await client.emit("my.app.next")
        XCTAssertLessThan(now() - began, 0.4)
        try await eventually { hub.received == ["my.app.event", "my.app.next"] }
        await client.close()
    }

    func testALinkOpenedWithKKDoesNotWait() async throws {
        let hub = MemoryHub()
        let client = try client(hub, try await pairedStore(hub))
        try await client.connect()
        let began = now()
        try await client.emit("my.app.event")
        XCTAssertLessThan(now() - began, 0.4)
        XCTAssertEqual(hub.patterns.last, "KKpsk0")
        await client.close()
    }

    func testALinkTheHubHasSpokenOnDoesNotWait() async throws {
        let hub = MemoryHub()
        hub.speaksFirst = true
        let client = try client(hub)
        let heard = AsyncGate()
        client.on("hub.ready") { _ in heard.open() }
        try await client.connect()
        try await heard.wait(timeout: 5, timeoutError: ThalovantTimeoutError("the hub never spoke"))
        let began = now()
        try await client.emit("my.app.event")
        XCTAssertLessThan(now() - began, 0.4)
        XCTAssertEqual(hub.patterns, ["XXpsk2"])
        await client.close()
    }

    func testAnAskDoesNotWaitForTheVerdict() async throws {
        let hub = MemoryHub()
        hub.answersQuestions = true
        let client = try client(hub)
        try await client.connect()
        let began = now()
        let reply = try await client.ask("bonjour", replySettle: 0)
        XCTAssertEqual(reply.text, "You said bonjour")
        XCTAssertLessThan(now() - began, 0.6)
        await client.close()
    }

    // MARK: Ended from here

    func testClosingTheClientWhileASendWaitsEndsItWithoutAnError() async throws {
        let hub = MemoryHub()
        let client = try client(hub)
        try await client.connect()
        let began = now()
        let sending = Task { try await client.emit("my.app.event") }
        try await eventually { hub.received == ["my.app.event"] }
        // The settle window's own wait, and the send's.
        try await eventually { client.transport.lifetime?.judged.waiterCount == 2 }
        await client.close()
        try await sending.value
        XCTAssertLessThan(now() - began, 0.7)
    }

    func testATeardownWhileASendWaitsIsAConnectionErrorAtOnce() async throws {
        let hub = MemoryHub()
        let client = try client(hub)
        try await client.connect()
        let began = now()
        let sending = Task { try await client.emit("my.app.event") }
        try await eventually { hub.received == ["my.app.event"] }
        // Not the caller's close(): the transport is taken down under it.
        await client.transport.disconnect()
        let error = await failure { try await sending.value } as? ThalovantConnectionError
        XCTAssertEqual(error?.kind, .other)
        XCTAssertLessThan(now() - began, 0.7)
        await client.close()
    }

    func testCancellingTheTaskWhileASendWaitsEndsItAsCancelled() async throws {
        let hub = MemoryHub()
        let client = try client(hub)
        try await client.connect()
        let began = now()
        let sending = Task { try await client.emit("my.app.event") }
        try await eventually { hub.received == ["my.app.event"] }
        // The settle window's own wait, and the send's.
        try await eventually { client.transport.lifetime?.judged.waiterCount == 2 }
        sending.cancel()
        let error = await failure { try await sending.value }
        XCTAssertTrue(error is CancellationError, String(describing: error))
        XCTAssertLessThan(now() - began, 0.7)
        XCTAssertTrue(client.transport.connected, "the link is another caller's too")
        await client.close()
    }

    // MARK: A program that is held up

    /// Holds every thread Swift tasks run on until `until`, and calls `held` on
    /// a thread of its own once they all are.
    private func holdTheTaskThreads(until: TimeInterval, held: @escaping @Sendable () -> Void) async {
        let threads = ProcessInfo.processInfo.activeProcessorCount
        let holding = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            for _ in 0..<threads where holding.wait(timeout: .now() + 0.2) == .timedOut { break }
            held()
        }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<(threads * 2) {
                group.addTask {
                    holding.signal()
                    while ProcessInfo.processInfo.systemUptime < until { usleep(2_000) }
                }
            }
        }
    }

    func testAProgramHeldPastTheWindowStillReadsTheHubsClose() async throws {
        for code in [1008, 1005] {
            let hub = MemoryHub()
            let client = try client(hub)
            try await client.connect()
            let since = try XCTUnwrap(client.transport.lifetime?.handshakeTime)
            let sending = Task { try await client.emit("my.app.event") }
            try await eventually { hub.received == ["my.app.event"] }
            let socket = try XCTUnwrap(hub.lastSocket)
            // The hub closes inside the window, while no task can run to read it.
            await holdTheTaskThreads(until: since + 1.1) { socket.closeNow(code) }
            assertKeyRejected(await failure { try await sending.value }, "held up past the window, close \(code)")
            await client.close()
        }
    }

    // MARK: Health

    func testHealthcheckOnALinkTheHubRefusesThrowsTheRefusal() async throws {
        for code in [1008, 1005] {
            for delayMs in [200, 0] {
                let hub = MemoryHub()
                hub.refusal = MemoryHub.Refusal(code: code, reads: 0, delayMs: delayMs)
                let client = try client(hub)
                assertKeyRejected(await failure { _ = try await client.healthcheck() }, "close \(code) after \(delayMs) ms")
                await client.close()
            }
        }
    }

    func testDoctorOnALinkTheHubRefusesFailsItsConnectCheckWithTheRefusal() async throws {
        for delayMs in [200, 0] {
            let hub = MemoryHub()
            hub.refusal = MemoryHub.Refusal(code: 1008, reads: 0, delayMs: delayMs)
            let client = try client(hub)
            let report = try await client.doctor()
            XCTAssertFalse(report.ok, "close after \(delayMs) ms")
            let connect = try XCTUnwrap(report.checks.first { $0.name == "connect" })
            XCTAssertFalse(connect.ok)
            XCTAssertTrue(connect.detail.contains("refused this client's Noise key"), connect.detail)
            await client.close()
        }
    }

    func testHealthOfALinkTheHubKeepsReadsAsBefore() async throws {
        let hub = MemoryHub()
        let client = try client(hub)
        let health = try await client.healthcheck()
        XCTAssertTrue(health.ok)
        XCTAssertEqual(health.connection, ThalovantConnectionInfo(phase: "ready"))
        let began = now()
        let report = try await client.doctor()
        XCTAssertTrue(report.ok)
        XCTAssertEqual(report.checks.last?.detail, "Authenticated WSS transport state.")
        XCTAssertLessThan(now() - began, 0.4, "a confirmed link is not waited on again")
        await client.close()
    }

    func testHealthOfALinkThatDropsWithoutARefusalIsNotOk() async throws {
        let hub = MemoryHub()
        hub.refusal = MemoryHub.Refusal(code: 1011, reads: 0, delayMs: 200)
        let client = try client(hub)
        let health = try await client.healthcheck()
        XCTAssertFalse(health.ok)
        XCTAssertFalse(health.connected)
        await client.close()
    }
}
