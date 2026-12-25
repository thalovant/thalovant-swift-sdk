import Foundation
import XCTest

@testable import ThalovantSDK

/// One deadline and one recovery window for a question, through every layer it
/// crosses: the cases of thalovant-python-sdk's
/// `tests/test_question_deadlines.py`, over the in-memory v3 Noise hub.
final class QuestionDeadlineTests: XCTestCase {
    private func connected() async throws -> (MemoryHub, ThalovantClient) {
        let hub = MemoryHub()
        hub.answersQuestions = true
        let transport = try hub.transport(store: MemoryNoiseStore())
        let client = ThalovantClient(
            identity: transport.identity, transport: transport, replySettle: 0.05, emptyReplyWait: 1)
        let first = try await client.ask("one", timeout: 25)
        XCTAssertEqual(first.text, "You said one")
        return (hub, client)
    }

    /// Another message, being written until `gate` opens.
    private func busy(_ hub: MemoryHub, _ client: ThalovantClient, until gate: AsyncGate) async throws -> Task<Void, Error> {
        try XCTUnwrap(hub.lastSocket).holdNextSend(gate)
        let ahead = Task { try await client.emit("ahead") }
        try await Task.sleep(nanoseconds: 200_000_000)
        return ahead
    }

    /// The link was only busy: it is the same one, it works, and the question in line never went out.
    private func assertOnlyTheNextOneIsSent(
        _ hub: MemoryHub, _ ask: () async throws -> ThalovantReply, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(hub.questions, ["one"], file: file, line: line)
        let next = try await ask()
        XCTAssertEqual(next.text, "You said two", file: file, line: line)
        XCTAssertEqual(hub.questions, ["one", "two"], file: file, line: line)
        XCTAssertEqual(hub.attempts, 1, "the healthy link was dropped", file: file, line: line)
    }

    private func failure(_ asking: () async throws -> ThalovantReply) async -> (error: Error?, took: TimeInterval) {
        let began = questionClock()
        do {
            _ = try await asking()
            return (nil, questionClock() - began)
        } catch { return (error, questionClock() - began) }
    }

    func testAQuestionBehindAnotherMessageIsNotWrittenAfterItsTimeout() async throws {
        let (hub, client) = try await connected()
        let gate = AsyncGate()
        let ahead = try await busy(hub, client, until: gate)
        let (error, took) = await failure { try await client.ask("too late", timeout: 0.4) }
        XCTAssertTrue(error is ThalovantTimeoutError, "\(String(describing: error))")
        XCTAssertLessThan(took, 1.5)
        gate.open()
        try await ahead.value
        try await assertOnlyTheNextOneIsSent(hub) { try await client.ask("two", timeout: 25) }
        await client.close()
    }

    func testAQuestionThatTimesOutInLineDoesNotDropTheSessionsLink() async throws {
        let (hub, client) = try await connected()
        let session = HubSession(connect: { client }, warm: false)
        try await session.connect()
        let gate = AsyncGate()
        let ahead = try await busy(hub, client, until: gate)
        let (error, _) = await failure { try await session.ask("too late", timeout: 0.4) }
        XCTAssertTrue(error is ThalovantTimeoutError, "\(String(describing: error))")
        gate.open()
        try await ahead.value
        XCTAssertTrue(session.held)
        try await assertOnlyTheNextOneIsSent(hub) { try await session.ask("two", timeout: 25) }
        await session.close()
    }

    func testAQuestionGivenUpWhileItStandsInLineIsWithdrawn() async throws {
        let (hub, client) = try await connected()
        let session = HubSession(connect: { client }, warm: false)
        try await session.connect()
        let gate = AsyncGate()
        let ahead = try await busy(hub, client, until: gate)
        let asking = Task { try await session.ask("never mind", timeout: 25) }
        try await Task.sleep(nanoseconds: 200_000_000)
        asking.cancel()
        let (error, _) = await failure { try await asking.value }
        XCTAssertTrue(error is CancellationError, "\(String(describing: error))")
        gate.open()
        try await ahead.value
        XCTAssertTrue(session.held)
        try await assertOnlyTheNextOneIsSent(hub) { try await session.ask("two", timeout: 25) }
        await session.close()
    }

    func testNothingIsWrittenAfterTheWindowASessionHandedOver() async throws {
        let (hub, client) = try await connected()
        let question = QuestionBudget(deadline: questionClock() + 20)
        _ = question.nextPause(doubting: LinkProof())
        // The window ends while the question stands in line, long before its timeout.
        try await Task.sleep(nanoseconds: UInt64((QuestionWait.window - 0.6) * 1_000_000_000))
        let gate = AsyncGate()
        let ahead = try await busy(hub, client, until: gate)
        let (error, took) = await failure {
            try await client.askWithin(
                "too late", timeout: 14, lang: "en-us", context: [:], sessionId: nil, requestId: nil,
                replySettle: nil, emptyReplyWait: nil, implicit: false, question: question)
        }
        XCTAssertTrue(error is ThalovantConnectionError, "\(String(describing: error))")
        XCTAssertLessThan(took, 1.5)
        XCTAssertTrue(question.heldBack)
        gate.open()
        try await ahead.value
        try await assertOnlyTheNextOneIsSent(hub) { try await client.ask("two", timeout: 25) }
        await client.close()
    }

    private final class Builds: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.locked { count } }
        func next() -> Int { lock.locked { count += 1; return count } }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var began: TimeInterval?
        func start() { lock.locked { began = questionClock() } }
        var elapsed: TimeInterval { lock.locked { began.map { questionClock() - $0 } ?? 0 } }
    }

    private func answering() -> RuntimeFake {
        let fake = RuntimeFake()
        fake.busAnswer = { [weak fake] context in
            fake?.deliver("speak", text: "ok", request: ThalovantEvent(name: "", data: [:], context: context).requestId)
        }
        return fake
    }

    /// The session opened the window; the client goes on with what is left of it.
    func testTheWindowASessionOpenedGoesOnInTheClient() async throws {
        let first = answering(), second = RuntimeFake()
        second.emitAction = { _ in
            second.connectError = ThalovantConnectionError("The hub is away.")
            await second.disconnect()
            var gone = ThalovantConnectionError("The link closed before the first byte.")
            gone.notSent = true
            throw gone
        }
        let one = try fakeClient(first), two = try fakeClient(second)
        let builds = Builds()
        let began = Clock()
        let session = HubSession(
            connect: {
                if builds.next() == 1 {
                    try await one.connect()
                    return one
                }
                if began.elapsed < 3 { throw ThalovantConnectionError("The hub is away.") }
                try await two.connect()
                return two
            }, warm: false)
        _ = try await session.ask("first", timeout: 25)
        first.emitAction = { _ in throw ThalovantConnectionError("The link closed.") }
        do {
            try await session.emit("drops the link")
            XCTFail("sent on a link that was gone")
        } catch {}
        began.start()
        let (error, _) = await failure { try await session.ask("second", timeout: 25) }
        XCTAssertTrue(error is ThalovantConnectionError, "\(String(describing: error))")
        XCTAssertGreaterThan(began.elapsed, 4.5)
        XCTAssertLessThan(began.elapsed, 8.5, "the client opened a window of its own")
        XCTAssertEqual(second.emitted.count, 1)
        await session.close()
    }

    func testADeadLinkThatIsSlowToCloseIsNotTheQuestionsTime() async throws {
        let release = AsyncGate()
        let dead = answering(), second = answering()
        let one = try fakeClient(dead), two = try fakeClient(second)
        let builds = Builds()
        let session = HubSession(
            connect: {
                let client = builds.next() == 1 ? one : two
                try await client.connect()
                return client
            }, warm: false)
        _ = try await session.ask("one", timeout: 25)
        dead.closing = release
        dead.emitAction = { _ in throw ThalovantConnectionError("The link closed.") }
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            release.open()
        }
        let (error, took) = await failure { try await session.ask("two", timeout: 0.5) }
        XCTAssertNotNil(error)
        XCTAssertLessThan(took, 2)
        // The next question waits for that close before it dials, no longer than it has.
        let (late, waited) = await failure { try await session.ask("three", timeout: 0.5) }
        XCTAssertTrue(late is ThalovantTimeoutError, "\(String(describing: late))")
        XCTAssertLessThan(waited, 2)
        XCTAssertEqual(builds.value, 1)
        release.open()
        let reply = try await session.ask("four", timeout: 25)
        XCTAssertEqual(reply.text, "ok")
        XCTAssertEqual(builds.value, 2)
        await session.close()
    }

    /// Given up before it stood in line: nothing was written, so nothing is wrong with the link.
    func testAQuestionGivenUpBeforeItStandsInLineLeavesTheLinkUp() async throws {
        let fake = answering()
        let client = try fakeClient(fake)
        let builds = Builds()
        let session = HubSession(
            connect: {
                _ = builds.next()
                try await client.connect()
                return client
            }, warm: false)
        _ = try await session.ask("one", timeout: 25)
        // The link is up, and the question's look at it does not return.
        fake.pausedConnect = true
        let asking = Task { try await session.ask("never mind", timeout: 25) }
        try await Task.sleep(nanoseconds: 200_000_000)
        asking.cancel()
        let (error, _) = await failure { try await asking.value }
        XCTAssertTrue(error is CancellationError, "\(String(describing: error))")
        XCTAssertTrue(session.held, "the healthy link was dropped")
        fake.pausedConnect = false
        let reply = try await session.ask("two", timeout: 25)
        XCTAssertEqual(reply.text, "ok")
        XCTAssertEqual(fake.emitted.count, 2)
        XCTAssertEqual(builds.value, 1)
        await session.close()

        let question = QuestionBudget(deadline: questionClock() + 20)
        question.leaveLine()
        XCTAssertTrue(question.heldBack)
        XCTAssertThrowsError(try question.standInLine()) { XCTAssertTrue($0 is CancellationError) }
    }

    /// Given up after it took its place and before the writer saw it. Only a
    /// transport that asks the place is known not to have written it.
    func testAQuestionGivenUpBeforeTheWriterSeesItIsNotWritten() throws {
        let gated = QuestionBudget(deadline: questionClock() + 20)
        let place = try gated.standInLine(gated: true)
        gated.leaveLine()
        XCTAssertTrue(gated.heldBack)
        XCTAssertThrowsError(try place.admit())

        let own = QuestionBudget(deadline: questionClock() + 20)
        _ = try own.standInLine()
        own.leaveLine()
        XCTAssertFalse(own.heldBack)
    }

    func testAFinishedQuestionIsFreed() throws {
        weak var kept: QuestionBudget?
        do {
            let question = QuestionBudget(deadline: questionClock() + 20)
            kept = question
            try question.standInLine().admit()
            question.leaveLine()
        }
        XCTAssertNil(kept)
    }

    /// The window ends while a redial hangs, long before the question's timeout.
    func testARedialThatHangsUntilTheWindowEndsIsAConnectionError() async throws {
        let fake = answering()
        let client = try fakeClient(fake)
        _ = try await client.ask("one", timeout: 25)
        fake.stalledConnect = true
        fake.emitAction = { _ in XCTFail("written") }
        // Its window is open already, as a session hands it over.
        let question = QuestionBudget(deadline: questionClock() + 20)
        _ = question.nextPause(doubting: LinkProof())
        let (error, took) = await failure {
            try await client.askWithin(
                "two", timeout: 20, lang: "en-us", context: [:], sessionId: nil, requestId: nil,
                replySettle: nil, emptyReplyWait: nil, implicit: false, question: question)
        }
        XCTAssertTrue(error is ThalovantConnectionError, "\(String(describing: error))")
        XCTAssertLessThan(took, 8)
        await client.close()
    }

    func testAnOlderWaitDoesNotTakeBackNewerProof() async throws {
        let proof = LinkProof()
        proof.cameUp()
        try await Task.sleep(nanoseconds: 2_000_000)
        let older = QuestionWait(deadline: questionClock() + 30)
        try await Task.sleep(nanoseconds: 2_000_000)
        proof.cameUp()
        proof.spent(older)
        XCTAssertTrue(proof.holds, "the link that came back was put in doubt")
        try await Task.sleep(nanoseconds: 2_000_000)
        proof.spent(QuestionWait(deadline: questionClock() + 30))
        XCTAssertFalse(proof.holds)
    }
}

/// The redaction and port tables of thalovant-python-sdk's
/// `docs/question-deadlines-porting.md`.
final class PortingTablesTests: XCTestCase {
    private func identity(_ fields: String) throws -> ThalovantIdentity {
        var json = try JSONDecoder().decode(JSONObject.self, from: Data(fields.utf8))
        for (key, value) in ["access_key": "k", "password": "p", "site_id": "s", "default_master": "wss://hub.example"] {
            json[key] = .string(value)
        }
        return try ThalovantIdentity(json: json)
    }

    func testRedactionIsTheSameAsPythons() throws {
        let cases: [(String, String)] = [
            ("\0https://user:pw@host", "\0https://host"),
            ("\0\u{0C}https:user:pw@host", "\0\u{0C}https:host"),
            ("\0//user:pw@host/x", "\0//host/x"),
            ("ht\ttps://user:pw@\nhost/a", "ht\ttps://\nhost/a"),
            ("ht\ttps:/user:p\nw@\r\nhost/a\nb", "ht\ttps:/\r\nhost/a\nb"),
            ("https://\tuser:pw@host", "https://\thost"),
            ("HTTPS://user:pw@Host/x?#", "HTTPS://Host/x?#"),
            ("https:user:pw@host", "https:host"),
            ("ws:/user:pw@host", "ws:/host"),
            ("https:///user:pw@host", "https:///host"),
            (#"https:\\user:pw@host/a@b"#, #"https:\\host/a@b"#),
            ("https://user:pw@[::1/hive", "https://[::1/hive"),
            ("mqtts://user:pw@host:8883/a@b", "mqtts://host:8883/a@b"),
            (#"mqtt:\\user:pw@host"#, #"mqtt:\\host"#),
            ("mqtt:/alice@example.com", "mqtt:/alice@example.com"),
            ("mqtt:///topic@name", "mqtt:///topic@name"),
            ("mqtt:alice@example.com", "mqtt:alice@example.com"),
            ("https://host/a@b", "https://host/a@b"),
            ("\u{A0}https:user:pw@host", "\u{A0}https:host"),
        ]
        for (given, expected) in cases {
            XCTAssertEqual(Array(redactedCredentials(given).utf8), Array(expected.utf8), given)
            // The strings inside a hub or client map go through the same function.
            let map: JSONObject = ["spec": .object(["note": .string(given)])]
            let result = BootstrapIdentityResult(identity: try identity("{}"), hub: map, client: map, endpoint: nil)
            for name in ["hub", "client"] {
                guard case .object(let shown)? = result.asJSON()[name], case .object(let spec)? = shown["spec"] else {
                    XCTFail("no \(name)")
                    continue
                }
                XCTAssertEqual(spec["note"]?.stringValue.map { Array($0.utf8) }, Array(expected.utf8), "\(name): \(given)")
            }
        }
    }

    func testPrintingASelectedEndpointShowsNoUserinfo() {
        let endpoint = SelectedHubEndpoint(hubProtocol: .wss, endpoint: "wss://zoe:LEAK@host.example/x")
        var dumped = ""
        dump(endpoint, to: &dumped)
        for shown in ["\(endpoint)", String(reflecting: endpoint), "\([endpoint])", dumped] {
            XCTAssertFalse(shown.contains("LEAK") || shown.contains("zoe"), shown)
            XCTAssertTrue(shown.contains("host.example/x"), shown)
        }
    }

    func testABlankPortHidesNoOther() throws {
        let cases: [(String, Int)] = [
            (#"{"defaultPort":"","port":5681}"#, 5681),
            (#"{"default_port":"","defaultPort":5681}"#, 5681),
            (#"{"defaultPort":null,"port":5681}"#, 5681),
            (#"{"defaultPort":"  ","port":5681}"#, 5681),
            (#"{"defaultPort":"  "}"#, 5679),
            (#"{"hub_http_port":5682,"port":"5681"}"#, 5681),
            (#"{"defaultPort":0,"port":5681}"#, 5679),
        ]
        for (fields, expected) in cases { XCTAssertEqual(try identity(fields).defaultPort, expected, fields) }
        for fields in [#"{"defaultPort":"nope","port":5681}"#, #"{"port":{}}"#] {
            XCTAssertThrowsError(try identity(fields), fields) { XCTAssertTrue($0 is ThalovantIdentityError) }
        }
    }
}
