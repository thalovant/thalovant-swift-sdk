import Foundation
import XCTest

@testable import ThalovantSDK

/// `HubSession.run()` follows a sleep and a new network, which nothing else
/// tells it of.
final class MovesTests: XCTestCase {
    private static let look: TimeInterval = 0.02
    /// No probe and no second step of the ladder within a test: only a move
    /// explains a new link.
    private static func slow(probe: TimeInterval = 60) -> HubSessionPolicy {
        try! HubSessionPolicy(
            retrySeconds: 30, retryCeilingSeconds: 120, probeSeconds: probe, settleSeconds: 0)
    }

    /// One that moves, and sleeps, when the test says so.
    private final class Computer: @unchecked Sendable {
        private let lock = NSLock()
        private var place = OwnAddresses()
        private var clock: TimeInterval = 0
        private var count = 0
        var address: String? {
            get { lock.locked { place.ipv4 } }
            set { lock.locked { place.ipv4 = newValue } }
        }
        var looks: Int { lock.locked { count } }
        var time: TimeInterval { lock.locked { clock } }
        func sleeps(_ seconds: TimeInterval) { lock.locked { clock += seconds } }
        func moves(every seconds: TimeInterval = MovesTests.look) -> Moves {
            Moves(every: seconds, clock: { self.lock.locked { self.clock } }, look: {
                self.lock.locked {
                    self.count += 1
                    return self.place
                }
            })
        }
    }

    /// Builds a client over a new link for every attempt.
    private final class Hub: @unchecked Sendable {
        private let lock = NSLock()
        private var links: [LinkFake] = []
        private var dials = 0, failed = 0
        private var offline = false, refusing = false, rekeyed = false
        private var gate: AsyncGate?
        var unreachable: Bool {
            get { lock.locked { offline } }
            set { lock.locked { offline = newValue } }
        }
        var refuses: Bool {
            get { lock.locked { refusing } }
            set { lock.locked { refusing = newValue } }
        }
        var hasAnotherKey: Bool {
            get { lock.locked { rekeyed } }
            set { lock.locked { rekeyed = newValue } }
        }
        /// Holds every dial until it opens.
        var dial: AsyncGate? {
            get { lock.locked { gate } }
            set { lock.locked { gate = newValue } }
        }
        var tries: Int { lock.locked { dials } }
        /// Attempts that failed, counted as they do.
        var failures: Int { lock.locked { failed } }
        var built: [LinkFake] { lock.locked { links } }
        func connect() async throws -> ThalovantClient {
            let away = lock.locked { () -> Bool in
                dials += 1
                return offline
            }
            try await dial?.wait(timeout: nil, timeoutError: nil)
            if away || refuses {
                lock.locked { failed += 1 }
                throw ThalovantConnectionError("no", kind: away ? .other : .refused)
            }
            if hasAnotherKey { throw ThalovantConnectionError("another key", kind: .keyChanged) }
            let link = LinkFake()
            let client = try fakeClient(link)
            try await client.connect()
            lock.locked { links.append(link) }
            return client
        }
    }

    private func session(_ hub: Hub, policy: HubSessionPolicy = slow()) -> HubSession {
        HubSession(connect: { try await hub.connect() }, policy: policy, warm: false)
    }

    private func pause(_ looks: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(looks * Self.look * 1_000_000_000))
    }

    /// `close()` ends the loop at once, and with it the looks.
    private func end(_ session: HubSession, _ runner: Task<Void, Error>, _ computer: Computer) async throws {
        await session.close()
        let ended = expectation(description: "run() ended")
        Task { try await runner.value; ended.fulfill() }
        await fulfillment(of: [ended], timeout: 2)
        let looks = computer.looks
        try await pause(5)
        XCTAssertEqual(computer.looks, looks)
    }

    private func answer(_ link: LinkFake, _ question: Int) {
        let asked = link.emitted.filter { $0.name == ThalovantEvents.recognizerLoopUtterance }[question]
        link.deliver(ThalovantEvents.speak, data: ["utterance": "answered"], context: asked.context)
        link.deliver("ovos.utterance.handled", context: asked.context)
    }

    private func questions(_ link: LinkFake) -> Int {
        link.emitted.filter { $0.name == ThalovantEvents.recognizerLoopUtterance }.count
    }

    func testALinkTheComputerMovedAwayFromIsReplacedOnce() async throws {
        let computer = Computer(), hub = Hub()
        let session = session(hub)
        let changes = session.stateChanges()
        let states = Task { () -> [Bool] in
            var seen: [Bool] = []
            for await state in changes { seen.append(state) }
            return seen
        }
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.connected && hub.built.count == 1 }
        try await pause(5)
        XCTAssertEqual(hub.built.count, 1)

        computer.address = "198.51.100.7"
        try await eventually { hub.built.count == 2 && session.connected }
        XCTAssertFalse(hub.built[0].connected, "the old link is closed")
        try await pause(10)
        XCTAssertEqual(hub.built.count, 2)
        try await end(session, runner, computer)
        let seen = await states.value
        XCTAssertEqual(seen, [true, false, true, false])
    }

    /// After a sleep every timer is due at once: the first one must not hide
    /// the others.
    func testASleepTheProbeWakesFromFirstIsStillSeen() async throws {
        let computer = Computer(), hub = Hub()
        let session = session(hub, policy: Self.slow(probe: 0.2))
        // The look would end long after the probe.
        let runner = Task { try await session.run(watching: computer.moves(every: 30)) }
        try await eventually { session.connected && computer.looks >= 4 }
        computer.sleeps(3600)
        try await eventually { hub.built.count == 2 && session.connected }
        try await pause(25)
        XCTAssertEqual(hub.built.count, 2)
        try await end(session, runner, computer)
    }

    func testALinkIsNotTakenFromUnderAQuestionAndRepliesGoOutBesideIt() async throws {
        let computer = Computer(), hub = Hub()
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.connected && hub.built.count == 1 }
        let link = hub.built[0]
        let asking = Task { try await session.ask("one", timeout: 30) }
        try await eventually { self.questions(link) == 1 }

        computer.address = "198.51.100.7"
        try await pause(5)
        // What the hub asks meanwhile can be part of the answer.
        let before = questionClock()
        try await session.reply(to: ThalovantEvent(name: "ask", data: [:], context: [:]), type: "ask.response")
        XCTAssertLessThan(questionClock() - before, 1)
        XCTAssertEqual(link.emitted.last?.name, "ask.response")
        XCTAssertEqual(hub.built.count, 1)
        XCTAssertTrue(session.connected && link.connected)

        answer(link, 0)
        let reply = try await asking.value
        XCTAssertEqual(reply.text, "answered")
        try await eventually { hub.built.count == 2 && session.connected }
        XCTAssertFalse(link.connected)
        try await pause(5)
        XCTAssertEqual(hub.built.count, 2)
        try await end(session, runner, computer)
    }

    func testALinkIsNotTakenFromUnderAnEmit() async throws {
        let computer = Computer(), hub = Hub(), sent = AsyncGate()
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.connected && hub.built.count == 1 }
        let link = hub.built[0]
        link.sendHold = sent
        let sending = Task { try await session.emit("speak") }
        try await eventually { link.emitted.count == 1 }
        computer.address = "198.51.100.7"
        let looks = computer.looks
        try await eventually { computer.looks >= looks + 4 }
        XCTAssertEqual(hub.built.count, 1)
        XCTAssertTrue(link.connected)
        sent.open()
        try await sending.value
        try await eventually { hub.built.count == 2 && session.connected }
        try await end(session, runner, computer)
    }

    func testALinkLeftBehindReachesNoHandler() async throws {
        let computer = Computer(), hub = Hub()
        let session = session(hub)
        let subscription = try session.on(ThalovantEvents.speak) { _ in }
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.connected && hub.built.count == 1 }
        let old = hub.built[0], bound = old.busCount
        computer.address = "198.51.100.7"
        try await eventually { hub.built.count == 2 && session.connected }
        XCTAssertEqual(old.busCount, bound - 1)
        XCTAssertEqual(hub.built[1].busCount, bound)
        subscription.close()
        XCTAssertEqual(hub.built[1].busCount, bound - 1)
        try await end(session, runner, computer)
    }

    func testCloseEndsRunAtOnceWhileTheLinkWaitsForAQuestionToBeOver() async throws {
        let computer = Computer(), hub = Hub()
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.connected && hub.built.count == 1 }
        let asking = Task { try await session.ask("one", timeout: 30) }
        try await eventually { self.questions(hub.built[0]) == 1 }
        computer.address = "198.51.100.7"
        try await pause(5)
        let closing = Task { await session.close() }
        let ended = expectation(description: "run() ended")
        Task { try await runner.value; ended.fulfill() }
        await fulfillment(of: [ended], timeout: 2)
        answer(hub.built[0], 0)
        let reply = try await asking.value
        XCTAssertEqual(reply.text, "answered")
        await closing.value
        XCTAssertEqual(hub.built.count, 1)
    }

    func testANewNetworkIsTriedAtOnce() async throws {
        let computer = Computer(), hub = Hub()
        hub.unreachable = true
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { hub.tries == 1 }
        try await pause(5)
        XCTAssertEqual(hub.tries, 1, "the ladder's first step is 30 s")

        hub.unreachable = false
        computer.address = "198.51.100.7"
        try await eventually { session.connected }
        XCTAssertEqual(hub.tries, 2)
        try await end(session, runner, computer)
    }

    func testALinkAnotherCallMadeDuringAWaitIsWatched() async throws {
        let computer = Computer(), hub = Hub()
        hub.unreachable = true
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { hub.failures == 1 }
        hub.unreachable = false
        try await session.connect()
        XCTAssertEqual(hub.built.count, 1)
        hub.built[0].drop()
        try await eventually { hub.built.count == 2 && session.connected }
        computer.address = "198.51.100.7"
        try await eventually { hub.built.count == 3 && session.connected }
        try await end(session, runner, computer)
    }

    /// It was made on the new network: only a move after its dial leaves it behind.
    func testALinkAnotherCallMadeAfterTheMoveIsKept() async throws {
        let computer = Computer(), hub = Hub()
        hub.unreachable = true
        let session = session(hub, policy: Self.slow(probe: 0.05))
        // No look of the watcher's own, which would dial before the other call.
        let runner = Task { try await session.run(watching: computer.moves(every: 30)) }
        try await eventually { hub.failures == 1 }
        hub.unreachable = false
        computer.address = "198.51.100.7"
        try await session.connect()
        let looks = computer.looks
        try await eventually { computer.looks >= looks + 4 }
        XCTAssertEqual(hub.built.count, 1)
        XCTAssertTrue(hub.built[0].connected)

        computer.address = "198.51.100.8"
        try await eventually { hub.built.count == 2 && session.connected }
        try await end(session, runner, computer)
    }

    /// A question can make its client dial again by itself.
    func testALinkAQuestionBroughtUpAfterTheMoveIsKept() async throws {
        let computer = Computer(), hub = Hub()
        let session = session(hub, policy: Self.slow(probe: 0.05))
        let runner = Task { try await session.run(watching: computer.moves(every: 30)) }
        try await eventually { session.connected && hub.built.count == 1 }
        let link = hub.built[0]
        let asking = Task { try await session.ask("one", timeout: 30) }
        try await eventually { self.questions(link) == 1 }
        computer.address = "198.51.100.7"
        link.drop()
        try await link.connect(timeout: 1)
        answer(link, 0)
        let reply = try await asking.value
        XCTAssertEqual(reply.text, "answered")
        let looks = computer.looks
        try await eventually { computer.looks >= looks + 4 }
        XCTAssertEqual(hub.built.count, 1)
        XCTAssertTrue(link.connected)

        computer.address = "198.51.100.8"
        try await eventually { hub.built.count == 2 && session.connected }
        try await end(session, runner, computer)
    }

    func testALinkAQuestionBroughtUpAgainIsNotDroppedAfterIt() async throws {
        let computer = Computer(), hub = Hub()
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.connected && hub.built.count == 1 }
        let link = hub.built[0]
        let asking = Task { try await session.ask("one", timeout: 30) }
        try await eventually { self.questions(link) == 1 }
        link.drop()
        try await pause(10)  // run() sees the drop, and waits for the question to be over
        try await link.connect(timeout: 1)
        answer(link, 0)
        let reply = try await asking.value
        XCTAssertEqual(reply.text, "answered")
        try await pause(5)
        XCTAssertEqual(hub.built.count, 1)
        XCTAssertTrue(link.connected)
        try await end(session, runner, computer)
    }

    /// Every dial of the real transport is told, and nothing but a dial.
    func testTheTransportTellsOfEachDial() async throws {
        let hub = MemoryHub(), dials = Computer()
        let transport = try hub.transport(store: MemoryNoiseStore())
        transport.onDial { dials.sleeps(1) }
        try await transport.connect()
        try await transport.connect()
        XCTAssertEqual(dials.time, 1)
        await transport.disconnect()
        try await transport.connect()
        XCTAssertEqual(dials.time, 2)
        await transport.disconnect()
    }

    /// The closing handshake of a link whose network is gone is never answered.
    func testAnOldLinkThatWentSilentDoesNotHoldTheNewOneUp() async throws {
        let computer = Computer(), hub = MemoryHub(), store = MemoryNoiseStore()
        hub.answersQuestions = true
        let session = HubSession(connect: {
            let transport = try hub.transport(store: store)
            let client = ThalovantClient(
                identity: transport.identity, transport: transport, replySettle: 0, emptyReplyWait: 0)
            try await client.connect()
            return client
        }, policy: Self.slow(), warm: false)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.connected && hub.clientPinned }

        let silent = try XCTUnwrap(hub.lastSocket)
        // Its hub waits for a word from it until it is closed.
        addTeardownBlock { silent.closeNow(0) }
        silent.goSilent()
        computer.address = "198.51.100.7"
        let moved = questionClock()
        try await eventually { hub.attempts == 2 && session.connected }
        XCTAssertLessThan(questionClock() - moved, 2)
        let reply = try await session.ask("hello", timeout: 5)
        XCTAssertEqual(reply.text, "You said hello")
        try await end(session, runner, computer)
    }

    func testAMoveStartsTheLadderAfreshAndLeavesTheRefusalClock() {
        var supervisor = LinkSupervisor()
        XCTAssertEqual(
            [0, 10, 30].map { supervisor.after(.refused, at: $0) },
            [.retry(after: 10), .retry(after: 20), .retry(after: 40)])
        supervisor.moved()
        XCTAssertEqual(supervisor.after(.refused, at: 70), .retry(after: 10))
        XCTAssertEqual(supervisor.after(.refused, at: 600), .giveUp(.refused))
    }

    func testOnlyAMoveAfterTheDialBeganLeavesALinkBehind() {
        let computer = Computer(), moves = computer.moves()
        moves.look()
        XCTAssertFalse(moves.leftBehind)
        let next = moves.next
        computer.address = "198.51.100.7"
        moves.look()
        XCTAssertTrue(moves.leftBehind && next.isOpen)
        XCTAssertFalse(moves.next.isOpen, "told once")
        moves.dialling()
        XCTAssertFalse(moves.leftBehind)
        // One the dial is the first to see is one before it.
        computer.address = nil
        moves.dialling()
        XCTAssertFalse(moves.leftBehind)
    }

    func testTwoLooksFarApartHadASleepBetween() {
        let computer = Computer(), moves = computer.moves()
        computer.sleeps(Moves.sleptSeconds)
        moves.look()
        XCTAssertFalse(moves.leftBehind, "20 s is not a sleep yet")
        computer.sleeps(Moves.sleptSeconds + 1)
        moves.look()
        XCTAssertTrue(moves.leftBehind)
    }

    func testALongDialIsNotASleep() async throws {
        let computer = Computer(), hub = Hub(), dial = AsyncGate()
        hub.dial = dial
        let session = session(hub)
        // Every look is five seconds after the last one.
        let moves = Moves(every: Self.look, clock: { computer.sleeps(5); return computer.time }, look: { OwnAddresses() })
        let runner = Task { try await session.run(watching: moves) }
        try await eventually { hub.tries == 1 }
        let began = computer.time
        try await eventually { computer.time > began + Moves.sleptSeconds * 3 }
        dial.open()
        try await eventually { session.connected }
        try await pause(5)
        XCTAssertEqual(hub.built.count, 1)
        await session.close()
        try await runner.value
    }

    func testALinkTheComputerSleptThroughTheDialOfIsReplacedOnce() async throws {
        let computer = Computer(), hub = Hub(), dial = AsyncGate()
        hub.dial = dial
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { hub.tries == 1 }
        computer.sleeps(3600)
        dial.open()
        try await eventually { hub.built.count == 2 && session.connected }
        try await pause(5)
        XCTAssertEqual(hub.built.count, 2)
        try await end(session, runner, computer)
    }

    func testADialThatFailedOverASleepIsTriedAgainAtOnce() async throws {
        let computer = Computer(), hub = Hub(), dial = AsyncGate()
        hub.dial = dial
        hub.unreachable = true
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { hub.tries == 1 }
        computer.sleeps(3600)
        hub.unreachable = false
        dial.open()
        try await eventually { session.connected }
        XCTAssertEqual(hub.tries, 2)
        try await end(session, runner, computer)
    }

    func testADialThatEndsTheSessionEndsItAfterAMoveToo() async throws {
        let computer = Computer(), hub = Hub(), dial = AsyncGate()
        hub.dial = dial
        hub.hasAnotherKey = true
        let session = session(hub)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { hub.tries == 1 }
        computer.address = "198.51.100.7"
        let looks = computer.looks
        try await eventually { computer.looks >= looks + 3 }
        dial.open()
        do {
            try await runner.value
            XCTFail("run() went on")
        } catch let error as ThalovantConnectionError { XCTAssertEqual(error.kind, .keyChanged) }
        XCTAssertEqual(hub.tries, 1)
        await session.close()
    }

    func testAMoveStartsTheLadderOfWarmAfreshToo() async throws {
        let time = Computer(), computer = Computer(), hub = Hub()
        hub.unreachable = true
        let session = HubSession(
            connect: { try await hub.connect() }, policy: Self.slow(), clock: { time.time }, warm: false)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { session.retryAt == 30 }
        time.sleeps(1000)
        computer.address = "198.51.100.7"
        try await eventually { session.retryAt > 1000 }
        XCTAssertEqual(session.retryAt, 1030, "one failure since the move")
        try await end(session, runner, computer)
    }

    /// Its refusals are over: one much later is not judged by their clock.
    func testALinkAnotherCallMadeEndsTheRefusals() async throws {
        let time = Computer(), computer = Computer(), hub = Hub()
        hub.refuses = true
        let session = HubSession(
            connect: { try await hub.connect() }, policy: Self.slow(), clock: { time.time }, warm: false)
        let runner = Task { try await session.run(watching: computer.moves()) }
        try await eventually { hub.failures == 1 }
        hub.refuses = false
        try await session.emit("hello")

        time.sleeps(3600)
        hub.refuses = true
        hub.built[0].drop()
        try await eventually { hub.failures == 2 }
        hub.refuses = false
        computer.address = "198.51.100.7"
        try await eventually { session.connected }
        try await end(session, runner, computer)
    }

    func testAReplyThatCannotBeEncodedLeavesTheLinkToTheQuestion() async throws {
        let hub = MemoryHub(), store = MemoryNoiseStore()
        let transport = try hub.transport(store: store)
        let client = ThalovantClient(identity: transport.identity, transport: transport)
        try await client.connect()
        do {
            try await client.reply(
                to: ThalovantEvent(name: "ask", data: [:], context: [:]), type: "ask.response",
                data: ["value": .number(.nan)])
            XCTFail("sent")
        } catch {}
        XCTAssertTrue(transport.connected)
        do {
            try await client.emit(ThalovantEvents.recognizerLoopUtterance, data: ["value": .number(.nan)])
            XCTFail("sent")
        } catch is ThalovantConnectionError {}
        XCTAssertEqual(client.utterancesInFlight().sends, 0, "the hub has nothing to refuse")
        try await client.emit("hello")
        XCTAssertEqual(hub.attempts, 1)
        await client.close()
    }

    func testAnEventThatCannotBeEncodedLeavesTheLinkUp() async throws {
        let hub = MemoryHub(), store = MemoryNoiseStore()
        let session = HubSession(connect: {
            let transport = try hub.transport(store: store)
            let client = ThalovantClient(identity: transport.identity, transport: transport)
            try await client.connect()
            return client
        }, policy: Self.slow(), warm: false)
        do {
            try await session.emit("event", data: ["value": .number(.nan)])
            XCTFail("sent")
        } catch is ThalovantConnectionError {}
        XCTAssertTrue(session.connected)
        try await session.emit("hello")
        XCTAssertEqual(hub.attempts, 1)
        await session.close()
    }

    func testAReplyDoesNotBringBackAClientTheSessionLeft() async throws {
        let link = LinkFake(), client = try fakeClient(link)
        try await client.connect()
        await client.letGo()
        do {
            try await client.reply(
                to: ThalovantEvent(name: "ask", data: [:], context: [:]), type: "ask.response",
                data: [:], context: [:], dials: false)
            XCTFail("sent")
        } catch is ThalovantConnectionError {}
        XCTAssertFalse(link.connected)
        XCTAssertTrue(link.emitted.isEmpty)
    }

    func testLookingUpTheWayOutNeverFails() {
        // Nothing on which address: this machine may move between two looks.
        let here = OwnAddresses.now()
        XCTAssertNotEqual(here.ipv4, "0.0.0.0")
        XCTAssertNotEqual(here.ipv4, "192.0.2.1")
        XCTAssertNotEqual(here.ipv6, "::")
        XCTAssertNotEqual(here.ipv6, "2001:db8::1")
    }
}
