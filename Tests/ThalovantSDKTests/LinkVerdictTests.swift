import Foundation
import XCTest

@testable import ThalovantSDK

/// The rules of one session's verdict, where the timing is the test's to set.
final class LinkVerdictTests: XCTestCase {
    private func opened(_ pattern: String = "XXpsk2") -> LinkLifetime {
        let link = LinkLifetime()
        link.pattern = pattern
        link.completeNoise()
        link.completeHandshake()
        return link
    }

    private func failure(_ operation: () async throws -> Void) async -> Error? {
        do { try await operation(); return nil } catch { return error }
    }

    func testAVerdictSettlesOnce() {
        let kept = opened()
        XCTAssertTrue(kept.undecided)
        XCTAssertFalse(kept.held)
        kept.hold()
        XCTAssertTrue(kept.held)
        kept.end(closeCode: 1011)
        XCTAssertTrue(kept.held, "a close after the hub confirmed the session changes nothing")

        let refused = opened()
        refused.end(closeCode: 1008)
        refused.hold()
        XCTAssertFalse(refused.held, "nothing holds a session that is over")
        XCTAssertTrue(refused.clientKeyRejected)

        XCTAssertTrue(opened("KKpsk0").held, "the hub answered KK with the key it pinned")
        XCTAssertFalse(LinkLifetime().undecided, "no handshake, no verdict to wait for")
    }

    func testACloseReadLateIsARefusalWhileTheVerdictIsOut() {
        func link(held: Bool) -> LinkLifetime {
            let link = LinkLifetime()
            link.pattern = "XXpsk2"
            link.completeHandshake(at: 100)
            if held { link.hold() }
            link.end(closeCode: 1008, at: 102)
            return link
        }
        XCTAssertTrue(link(held: false).refused, "nobody had found the link open past the window")
        XCTAssertFalse(link(held: true).refused, "the link outlived the window: a drop")
    }

    func testARefusalReadBeforeTheSendLooksStandsThoughTheCallerClosed() async {
        let link = opened()
        let error = await failure {
            try await sendConfirmed(on: link, hungUp: { _ in true }) { _ in
                link.end(closeCode: 1008)
                link.endHere(closeCode: nil)
            }
        }
        XCTAssertEqual((error as? ThalovantConnectionError)?.clientKeyRejected, true, String(describing: error))
    }

    func testTheCallerClosingDuringTheWriteEndsTheSendQuietly() async {
        let link = opened()
        let error = await failure {
            try await sendConfirmed(on: link, hungUp: { _ in true }) { _ in link.endHere(closeCode: nil) }
        }
        XCTAssertNil(error)
    }

    func testARefusalAlreadyOnTheSocketStandsWhenThisSideDisconnects() async {
        let link = opened()
        let error = await failure {
            try await sendConfirmed(on: link, hungUp: { _ in true }) { _ in link.endHere(closeCode: 1005) }
        }
        XCTAssertEqual((error as? ThalovantConnectionError)?.clientKeyRejected, true, String(describing: error))
    }

    func testASendIsToldAboutTheSessionItWroteOn() async {
        let first = opened(), second = opened()
        first.end(closeCode: 1008)
        second.hold()
        let kept = await failure { try await sendConfirmed(on: first, hungUp: { _ in false }) { $0(second) } }
        XCTAssertNil(kept, "the frame went out on the second session, which the hub holds")
        let refused = await failure { try await sendConfirmed(on: second, hungUp: { _ in false }) { $0(first) } }
        XCTAssertEqual((refused as? ThalovantConnectionError)?.clientKeyRejected, true)
    }

    func testAFailedWriteWaitsForTheCloseThatBrokeTheLink() async {
        let link = opened()
        Task {
            try? await eventually { link.judged.waiterCount == 1 }
            link.end(closeCode: 1008)
        }
        let error = await failure {
            try await sendConfirmed(on: link, hungUp: { _ in false }) { _ in throw ThalovantConnectionError("write failed") }
        }
        XCTAssertEqual((error as? ThalovantConnectionError)?.clientKeyRejected, true, String(describing: error))

        let dropped = opened()
        dropped.end(closeCode: 1011)
        let own = await failure {
            try await sendConfirmed(on: dropped, hungUp: { _ in false }) { _ in throw ThalovantConnectionError("write failed") }
        }
        XCTAssertEqual((own as? ThalovantConnectionError)?.message, "write failed", "no refusal: the write's own error")
    }

    func testAWriteThatFailsLeavesTheReaderTimeToReadTheHubsClose() async throws {
        let hub = MemoryHub()
        let transport = try hub.transport(store: MemoryNoiseStore())
        try await transport.connect()
        let link = try XCTUnwrap(transport.lifetime), socket = try XCTUnwrap(hub.lastSocket)
        try await eventually { hub.clientPinned }
        socket.failNextSend()
        Task {
            try? await Task.sleep(nanoseconds: 80_000_000)
            await socket.closeFromHub(1008, lateMs: 0)
        }
        let error = await failure { try await transport.emitBus(type: "my.app.event", data: [:], context: [:]) }
        XCTAssertEqual((error as? ThalovantConnectionError)?.clientKeyRejected, true, String(describing: error))
        XCTAssertTrue(link.refused)
        await transport.disconnect()
    }

    func testARefusalReadWinsOverTheTasksCancellation() async {
        let link = opened()
        let sending = Task {
            try await sendConfirmed(on: link, hungUp: { _ in false }) { _ in
                link.end(closeCode: 1008)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let error = await failure { try await sending.value }
        XCTAssertEqual((error as? ThalovantConnectionError)?.clientKeyRejected, true, String(describing: error))
    }

    func testCancellingWhileALateCodeIsAwaitedIsCancelled() async {
        let link = opened()
        link.end(closeCode: nil)
        let sending = Task { try await sendConfirmed(on: link, hungUp: { _ in false }) { _ in } }
        try? await eventually { link.coded.waiterCount == 1 }
        sending.cancel()
        let error = await failure { try await sending.value }
        XCTAssertTrue(error is CancellationError, String(describing: error))
    }

    func testClosingAnotherConnectionIsNotHangingUpOnThisOne() async throws {
        let hub = MemoryHub()
        let transport = try hub.transport(store: MemoryNoiseStore())
        let client = ThalovantClient(identity: transport.identity, transport: transport)
        try await client.connect()
        let first = try XCTUnwrap(transport.lifetime)
        try XCTUnwrap(hub.lastSocket).closeNow(1011)
        try await first.ended.wait(timeout: 5, timeoutError: ThalovantTimeoutError("never ended"))
        try await client.connect()
        let second = try XCTUnwrap(transport.lifetime)
        XCTAssertFalse(first === second)
        await client.close()
        XCTAssertTrue(second.callerHungUp)
        XCTAssertFalse(first.callerHungUp, "the caller never closed the connection the hub dropped")
    }

    func testATransportThatCannotTellIsNotWaitedOn() async {
        let error = await failure { try await sendConfirmed(on: nil, hungUp: { _ in false }) { _ in } }
        XCTAssertNil(error)
    }

    func testConfirmedSaysWhatConnectedDoesNot() async throws {
        let hub = MemoryHub()
        let transport = try hub.transport(store: MemoryNoiseStore())
        try await transport.connect()
        XCTAssertTrue(transport.connected && transport.handshakeComplete)
        XCTAssertFalse(transport.confirmed, "the hub may still refuse this key")
        try await eventually { transport.confirmed }
        await transport.disconnect()
        XCTAssertFalse(transport.confirmed)
    }

    func testAnotherCallLettingGoOfTheClientIsNotTheCallerHangingUp() async throws {
        let hub = MemoryHub()
        let transport = try hub.transport(store: MemoryNoiseStore())
        let client = ThalovantClient(identity: transport.identity, transport: transport)
        try await client.connect()
        let sending = Task { try await client.emit("my.app.event") }
        try await eventually { hub.received == ["my.app.event"] }
        await client.letGo()
        let error = await failure { try await sending.value } as? ThalovantConnectionError
        XCTAssertEqual(error?.kind, .other, "returned as sent, though the caller never closed")
        await client.close()
    }
}
