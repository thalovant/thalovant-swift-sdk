import Foundation
import XCTest

@testable import ThalovantSDK

/// How an ask ends when nothing is said, against the vectors every SDK shares.
///
/// `contracts/conformance/no-reply-vectors.json` in the Python SDK, vendored
/// here and pinned by the parity contract: handled with nothing said is a
/// timeout of kind `.noReply`, and a hub that never said it finished is a plain
/// one.
final class NoReplyVectorTests: XCTestCase {

    private func deliver(_ events: [JSONObject], to fake: RuntimeFake, query: Bool, request: String) {
        for event in events {
            let name = event["type"]?.stringValue ?? ""
            let text = event["data"]?.objectValue?["utterance"]?.stringValue ?? ""
            if query {
                fake.reply(request, name, text)
            } else {
                fake.deliver(name, text: text, request: request)
            }
        }
    }

    /// One ask, or query, that the hub answers with `events` and then silence.
    private func run(
        _ events: [JSONObject], query: Bool, timeout: TimeInterval = 0.3, emptyReplyWait: TimeInterval = 0
    ) async throws -> ThalovantReply {
        let fake = RuntimeFake()
        let sdk = try fakeClient(fake)
        if query {
            fake.queryAnswer = { _ in self.deliver(events, to: fake, query: true, request: "fixture") }
            return try await sdk.query("stop", timeout: timeout, queryId: "fixture")
        }
        fake.busAnswer = { _ in self.deliver(events, to: fake, query: false, request: "fixture") }
        return try await sdk.ask("stop", timeout: timeout, requestId: "fixture", emptyReplyWait: emptyReplyWait)
    }

    private func event(_ name: String, _ utterance: String? = nil) -> JSONObject {
        ["type": .string(name), "data": .object(utterance.map { ["utterance": .string($0)] } ?? [:])]
    }

    /// The timeout an ask ended with; fails the test on anything else.
    private func timeoutError(
        _ events: [JSONObject], query: Bool, timeout: TimeInterval = 0.3, emptyReplyWait: TimeInterval = 0,
        _ name: String
    ) async throws -> ThalovantTimeoutError {
        do {
            let reply = try await run(events, query: query, timeout: timeout, emptyReplyWait: emptyReplyWait)
            XCTFail("\(name): expected a timeout, got a reply: \(reply.text)")
        } catch let error as ThalovantTimeoutError {
            return error
        }
        throw ThalovantRuntimeError("\(name): no timeout")
    }

    func testAnAskEndsTheWayItsVectorNames() async throws {
        let cases = try XCTUnwrap(loadVectors("no-reply-vectors")["cases"]?.arrayValue).compactMap(\.objectValue)
        var kinds: Set<String> = []
        var transports: Set<String> = []
        for row in cases {
            let name = row["name"]?.stringValue ?? ""
            let transport = row["transport"]?.stringValue ?? ""
            XCTAssertTrue(["bus", "query"].contains(transport), "\(name): unknown transport \(transport)")
            let query = transport == "query"
            let events = (row["events"]?.arrayValue ?? []).compactMap(\.objectValue)
            let expect = try XCTUnwrap(row["expect"]?.objectValue)
            let kind = expect["kind"]?.stringValue ?? ""
            kinds.insert(kind)
            transports.insert(transport)
            switch kind {
            case "reply":
                let reply = try await run(events, query: query)
                XCTAssertEqual(reply.text, expect["text"]?.stringValue, name)
            case "unanswered":
                do {
                    _ = try await run(events, query: query)
                    XCTFail("\(name): expected an unanswered question")
                } catch is ThalovantUnansweredError {
                } catch {
                    XCTFail("\(name): wanted an unanswered question, got \(error)")
                }
            case "no_reply":
                let error = try await timeoutError(events, query: query, name)
                XCTAssertEqual(error.kind, .noReply, name)
            case "timeout":
                let error = try await timeoutError(events, query: query, name)
                XCTAssertEqual(error.kind, .other, "\(name): the hub never answered")
                XCTAssertTrue(error.message.hasPrefix("Hub did not "), "\(name): \(error.message)")
            default:
                XCTFail("\(name): unknown expectation \(kind)")
            }
        }
        // A copy that quietly lost a case would still pass.
        XCTAssertEqual(kinds, ["no_reply", "timeout", "reply", "unanswered"])
        XCTAssertEqual(transports, ["bus", "query"])
    }

    func testAHubThatNeverSaidItFinishedIsAPlainTimeout() async throws {
        // Something arrived, but not the end of the turn.
        let blank = try await timeoutError(
            [event(ThalovantEvents.speak, "  ")], query: false, "a blank speak and then silence")
        XCTAssertEqual(blank.kind, .other)
        XCTAssertEqual(blank.message, "Hub did not finish handling the utterance within the request budget.")
        // `ovos.utterance.handled` does not complete a query.
        let handled = try await timeoutError(
            [event(ThalovantEvents.utteranceHandled)], query: true, "a query handled but never completed")
        XCTAssertEqual(handled.kind, .other)
        XCTAssertEqual(handled.message, "Hub did not complete the request in time.")
    }

    func testAFinishedTurnWithNothingSaidIsNoReply() async throws {
        // The deadline cuts the empty-reply window short; the hub had finished.
        let cut = try await timeoutError(
            [event(ThalovantEvents.utteranceHandled)], query: false, timeout: 0.2, emptyReplyWait: 60,
            "handled, then the deadline inside the empty-reply window")
        XCTAssertEqual(cut.kind, .noReply)
        XCTAssertEqual(cut.message, "Hub handled the utterance but did not emit a speak reply within 60000ms.")
        let blank = try await timeoutError(
            [event(ThalovantEvents.speak, " "), event("hive.query.complete")], query: true,
            "a blank speak in a completed query")
        XCTAssertEqual(blank.kind, .noReply)
        XCTAssertEqual(blank.message, "Hub completed the query without a speak reply.")
    }

    func testNoReplyIsStillATimeout() async throws {
        for (end, query) in [(ThalovantEvents.utteranceHandled, false), ("hive.query.complete", true)] {
            do {
                _ = try await run([event(end)], query: query)
                XCTFail("expected a timeout")
            } catch let error as any ThalovantTimeoutFailure {
                XCTAssertTrue(error is ThalovantTimeoutError, "existing `catch is ThalovantTimeoutError` matches")
            }
        }
        XCTAssertEqual(ThalovantTimeoutError("A deadline.").kind, .other)
    }

    /// Delivers `ovos.utterance.handled` while the conversation store is held,
    /// and says how many bus handlers the ask still had after a moment. In one
    /// synchronous function, so the lock is taken and released on one thread.
    private func handlersWhileTheStoreIsHeld(_ sdk: ThalovantClient, _ fake: LinkFake) -> Int {
        sdk.correlationLock.lock()
        defer { sdk.correlationLock.unlock() }
        Thread.detachNewThread {
            fake.deliver(
                ThalovantEvents.utteranceHandled,
                context: ["request_id": "r", "session": ["session_id": "s", "response_mode": "converse"]])
        }
        Thread.sleep(forTimeInterval: 0.5)
        return fake.busCount
    }

    func testTheHandledTurnIsRecordedBeforeNoReplyIsThrown() async throws {
        let fake = LinkFake()
        let sdk = try fakeClient(fake)
        let ask = Task { try await sdk.ask("stop", timeout: 5, sessionId: "s", requestId: "r") }
        defer { ask.cancel() }
        try await eventually { fake.emitted.count == 1 }
        // The ask removes its handler as it throws. It must not get there
        // while what the turn said is still waiting to be recorded.
        XCTAssertEqual(handlersWhileTheStoreIsHeld(sdk, fake), 1, "thrown before the turn was recorded")
        do {
            _ = try await ask.value
            XCTFail("expected no reply")
        } catch let error as ThalovantTimeoutError {
            XCTAssertEqual(error.kind, .noReply)
        }
        // The link is kept, so the next ask carries what the silent turn said.
        let next = Task { try await sdk.ask("again", timeout: 5, sessionId: "s", requestId: "n") }
        defer { next.cancel() }
        try await eventually { fake.emitted.count == 2 }
        XCTAssertEqual(fake.emitted[1].context["session"]?["response_mode"], "converse")
    }

    func testASessionKeepsItsLinkOnNoReplyAndDropsItOnATimeout() async throws {
        let fake = RuntimeFake()
        let connected = try fakeClient(fake)
        let session = HubSession(connect: { connected }, warm: false)
        fake.busAnswer = { context in
            fake.deliver(ThalovantEvents.utteranceHandled, request: context["request_id"]?.stringValue)
        }
        for _ in 0..<2 {
            do {
                _ = try await session.ask("stop", timeout: 5)
                XCTFail("expected no reply")
            } catch let error as ThalovantTimeoutError {
                XCTAssertEqual(error.kind, .noReply)
            }
            XCTAssertTrue(session.held)
            XCTAssertTrue(fake.connected)
        }
        // A hub that never answered may be a dead link: that one is dropped.
        fake.busAnswer = nil
        do {
            _ = try await session.ask("stop", timeout: 0.1)
            XCTFail("expected a timeout")
        } catch let error as ThalovantTimeoutError {
            XCTAssertEqual(error.kind, .other)
        }
        XCTAssertFalse(session.held)
        XCTAssertFalse(fake.connected)
        await session.close()
    }
}
