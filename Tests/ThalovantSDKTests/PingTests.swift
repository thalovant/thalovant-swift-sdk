import Foundation
import XCTest

@testable import ThalovantSDK

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A link that dies without a word ends, and no other does. Over the in-memory
/// hub, and over URLSession's own WebSocket to the same hub behind a real
/// socket, where this system's URLSession has one.
final class PingTests: XCTestCase {
    private static let times = PingTimes(quiet: 0.2, answer: 0.3)

    /// A hub, and the means to make its links go wrong.
    private struct Peer {
        let hub = MemoryHub(), store = MemoryNoiseStore()
        var listener: LoopbackHub?
        var name: String { listener == nil ? "in memory" : "over a real socket" }

        func transport(times: PingTimes = PingTests.times) throws -> HiveMindWSSTransport {
            guard let listener else { return try hub.transport(store: store, pingTimes: times) }
            let identity = try ThalovantIdentity(json: [
                "access_key": "hub-access", "password": .string(hub.password),
                "default_master": .string("ws://127.0.0.1:\(listener.port)"), "site_id": "site",
            ])
            return HiveMindWSSTransport(
                identity: identity, noiseStore: store, socketFactory: URLSessionHiveSocket.factory,
                pingTimes: times, derivePSK: cheapPSK)
        }
        /// The links of now stay open and carry nothing any more.
        func mute() { if let listener { listener.mute() } else { hub.lastSocket?.goSilent() } }
        func ignorePings() { if let listener { listener.ignorePings() } else { hub.lastSocket?.ignorePings() } }
        var pings: Int { listener?.pings ?? hub.lastSocket?.pingCount ?? 0 }
    }

    /// Runs `scenario` against both.
    private func forEachPeer(_ scenario: (Peer) async throws -> Void) async throws {
        try await scenario(Peer())
        var real = Peer()
        let listener = try LoopbackHub(real.hub)
        defer { listener.stop() }
        real.listener = listener
        let probe = try real.transport()
        do { try await probe.connect() } catch let error as ThalovantConnectionError
            where error.message.contains("no WebSocket support") {
            print("PingTests: this URLSession has no WebSocket; only the in-memory hub was used.")
            return
        }
        await probe.disconnect()
        try await scenario(real)
    }

    private func pause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func client(_ transport: HiveMindWSSTransport) -> ThalovantClient {
        ThalovantClient(identity: transport.identity, transport: transport)
    }

    func testTheTimesAreThoseOfThePythonSDK() {
        XCTAssertEqual(PingTimes().quiet, 20)
        XCTAssertEqual(PingTimes().answer, 10)
    }

    func testALinkThatWentSilentEndsAndRunDialsAgain() async throws {
        try await forEachPeer { peer in
            let before = peer.hub.attempts
            let session = HubSession(connect: {
                let client = self.client(try peer.transport())
                try await client.connect()
                return client
            }, policy: try HubSessionPolicy(retrySeconds: 30, retryCeilingSeconds: 120, probeSeconds: 60, settleSeconds: 0), warm: false)
            let changes = session.stateChanges()
            let states = Task { () -> [Bool] in
                var seen: [Bool] = []
                for await state in changes { seen.append(state) }
                return seen
            }
            let runner = Task { try await session.run() }
            try await eventually { session.connected }
            peer.mute()
            let muted = questionClock()
            try await eventually { peer.hub.attempts == before + 2 && session.connected }
            let took = questionClock() - muted
            XCTAssertGreaterThan(took, 0.3, peer.name)
            XCTAssertLessThan(took, 2.5, peer.name)
            try await pause(1)
            XCTAssertEqual(peer.hub.attempts, before + 2, "the new link stays, \(peer.name)")
            await session.close()
            try await runner.value
            let seen = await states.value
            XCTAssertEqual(seen, [true, false, true, false], peer.name)
        }
    }

    /// For whoever waits on it, it is the hub's drop: no close of ours, and no refusal.
    func testASilentLinkEndsLikeADroppedOne() async throws {
        try await forEachPeer { peer in
            let transport = try peer.transport()
            try await transport.connect()
            let link = try XCTUnwrap(transport.lifetime)
            peer.mute()
            try await link.ended.wait(timeout: 5, timeoutError: ThalovantTimeoutError("still up"))
            XCTAssertFalse(transport.connected, peer.name)
            XCTAssertFalse(link.closedHere, peer.name)
            XCTAssertFalse(link.refused, peer.name)
            // The hub sent none. Apple's URLSession then reports ours, which refuses nobody.
            XCTAssertTrue([nil, 1001].contains(link.closeCode), "\(String(describing: link.closeCode)), \(peer.name)")
            XCTAssertEqual(transport.lastError, "HiveMind WSS connection failed: The hub did not answer a ping.")
            do {
                try await transport.emitBus(type: "event", data: [:], context: [:])
                XCTFail("sent, \(peer.name)")
            } catch is ThalovantConnectionError {}
            await transport.disconnect()
        }
    }

    /// Many times over, with a question under way that the hub never answers.
    func testAHubThatOnlyAnswersPingsKeepsItsLink() async throws {
        try await forEachPeer { peer in
            let transport = try peer.transport(times: PingTimes(quiet: 0.1, answer: 0.5))
            let client = client(transport)
            try await client.connect()
            let link = try XCTUnwrap(transport.lifetime), before = peer.pings
            let asking = Task { try? await client.ask("one", timeout: 30) }
            try await eventually { peer.hub.questions == ["one"] }
            try await eventually { peer.pings >= before + 12 }
            XCTAssertFalse(link.ended.isOpen, peer.name)
            await client.close()
            asking.cancel()
            _ = await asking.value
        }
    }

    func testAnyFrameCountsAsAnAnswer() async throws {
        try await forEachPeer { peer in
            peer.hub.answersQuestions = true
            let transport = try peer.transport(times: PingTimes(quiet: 0.05, answer: 0.5))
            let client = client(transport)
            try await client.connect()
            peer.ignorePings()
            let link = try XCTUnwrap(transport.lifetime), before = peer.pings
            let until = questionClock() + 2
            while questionClock() < until {
                _ = try await client.ask("one", timeout: 5)
                try await pause(0.15)
            }
            XCTAssertFalse(link.ended.isOpen, peer.name)
            XCTAssertGreaterThan(peer.pings, before + 3, peer.name)
            // And with nothing at all it ends.
            try await link.ended.wait(timeout: 5, timeoutError: ThalovantTimeoutError("still up"))
            await client.close()
        }
    }

    /// A handler that takes its time keeps the reader from what the hub sends.
    func testAHandlerThatBlocksTheReaderDoesNotMakeTheHubSilent() async throws {
        try await forEachPeer { peer in
            peer.hub.answersQuestions = true
            let transport = try peer.transport()
            try await transport.connect()
            peer.ignorePings()
            let link = try XCTUnwrap(transport.lifetime)
            let entered = AsyncGate(), left = AsyncGate()
            let id = transport.addBusHandler { message in
                guard message["type"]?.stringValue == ThalovantEvents.speak, !entered.isOpen else { return }
                entered.open()
                Thread.sleep(forTimeInterval: 1.5)
                left.open()
            }
            try await transport.emitBus(
                type: ThalovantEvents.recognizerLoopUtterance, data: ["utterances": ["one"]], context: [:])
            try await entered.wait(timeout: 5, timeoutError: ThalovantTimeoutError("not heard"))
            try await left.wait(timeout: 5, timeoutError: ThalovantTimeoutError("still blocked"))
            XCTAssertFalse(link.ended.isOpen, "three times as long as a silent link lasts, \(peer.name)")
            transport.removeBusHandler(id)
            // Once it reads again, the silence is the hub's own.
            try await link.ended.wait(timeout: 5, timeoutError: ThalovantTimeoutError("still up"))
        }
    }

    /// The hub's answer can lie unread after the program, or the whole
    /// computer, stood still: it gets its time again.
    func testTimeInWhichTheProgramStoodStillIsNotSilence() async throws {
        let pings = Count(), looks = Count()
        // The clock is five seconds on at the end of the third of the ten
        // waits: each looks at it twice.
        let hearing = Hearing(now: {
            let stoodStill = pings.value > 1 || (pings.value == 1 && looks.add() >= 6)
            return questionClock() + (stoodStill ? 5 : 0)
        })
        let began = questionClock()
        try await hearing.waitForSilence(PingTimes(quiet: 0, answer: 1)) { _ in pings.add() }
        XCTAssertGreaterThan(pings.value, 1)
        XCTAssertGreaterThan(questionClock() - began, 1.25, "three waits, then all ten again")
    }

    func testAPingThatCouldNotBeSentIsSentAgain() async throws {
        let hearing = Hearing(), pings = Count()
        let waiting = Task {
            try await hearing.waitForSilence(PingTimes(quiet: 0.2, answer: 1)) { done in
                done(pings.add() == 1 ? ThalovantConnectionError("The socket is full.") : nil)
            }
        }
        try await eventually { pings.value >= 4 }
        waiting.cancel()
        _ = await waiting.result
    }

    /// A clock can stand on one tick from a ping to its answer.
    func testAnAnswerInTheTickOfItsPingCounts() async throws {
        let hearing = Hearing(now: { (questionClock() * 5).rounded(.down) / 5 }), pings = Count()
        let waiting = Task {
            try await hearing.waitForSilence(PingTimes(quiet: 0.2, answer: 0.3)) { done in
                pings.add()
                done(nil)
            }
            XCTFail("called silent after \(pings.value) pings")
        }
        try await eventually { pings.value >= 6 }
        waiting.cancel()
        _ = await waiting.result
    }

    /// With the times of every day: a timer left behind would run for 20 seconds.
    func testNothingOutlivesTheLink() async throws {
        try await forEachPeer { peer in
            for hangsUp in [true, false] {
                let transport = try peer.transport(times: PingTimes())
                try await transport.connect()
                let pinger = try XCTUnwrap(transport.pinger)
                if hangsUp { await transport.disconnect() } else { await peer.hub.cut() }
                let ended = expectation(description: "the pings ended")
                Task { await pinger.value; ended.fulfill() }
                await fulfillment(of: [ended], timeout: 2)
                XCTAssertNil(transport.pinger, peer.name)
            }
        }
    }

    func testAnOldLinkDoesNotEndANewOne() async throws {
        try await forEachPeer { peer in
            let transport = try peer.transport()
            try await transport.connect()
            peer.mute()
            let before = peer.pings
            try await eventually { peer.pings > before }
            await transport.disconnect()
            try await transport.connect()
            let link = try XCTUnwrap(transport.lifetime)
            try await pause(1)
            XCTAssertFalse(link.ended.isOpen, peer.name)
            await transport.disconnect()
        }
    }

    /// A ping does not take its turn behind a message being written.
    func testAPingGoesOutBesideAWrite() async throws {
        let hub = MemoryHub(), gate = AsyncGate()
        let transport = try hub.transport(store: MemoryNoiseStore(), pingTimes: PingTimes(quiet: 0.05, answer: 1))
        try await transport.connect()
        let socket = try XCTUnwrap(hub.lastSocket)
        socket.holdNextSend(gate)
        let sending = Task { try await transport.emitBus(type: "event", data: [:], context: [:]) }
        try await eventually { socket.sendHeld }
        let before = socket.pingCount
        try await eventually { socket.pingCount >= before + 3 }
        XCTAssertTrue(socket.sendHeld)
        gate.open()
        try await sending.value
        try await eventually { hub.received == ["event"] }
        await transport.disconnect()
    }

    /// Messages of several frames arrive whole among many pings.
    func testPingsBreakNoFrame() async throws {
        try await forEachPeer { peer in
            let transport = try peer.transport(times: PingTimes(quiet: 0.001, answer: 5))
            try await transport.connect()
            let before = peer.pings
            let long = String(repeating: "a long text ", count: 12_000)
            var sent = 0
            while sent < 2 || peer.pings <= before + 4 {
                try await transport.emitBus(type: "event", data: ["text": .string(long)], context: [:])
                sent += 1
            }
            try await eventually(20) { peer.hub.receivedMessages.count == sent }
            XCTAssertTrue(peer.hub.receivedMessages.allSatisfy { $0.data["text"]?.stringValue == long }, peer.name)
            XCTAssertTrue(transport.connected, peer.name)
            await transport.disconnect()
        }
    }
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.locked { count } }
    @discardableResult func add() -> Int { lock.locked { count += 1; return count } }
}

/// An accepted connection, closed when the last thread that uses it lets go.
private final class Connection: @unchecked Sendable {
    let descriptor: Int32
    init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }
    func hangUp() { shutdown(descriptor, Int32(SHUT_RDWR)) }
}

/// `hub` behind a real socket on loopback: the server's side of RFC 6455, no
/// more of it than a client's frames need.
private final class LoopbackHub: @unchecked Sendable {
    let port: Int
    private let hub: MemoryHub
    private let listening: Int32
    private let lock = NSLock()
    private var connections: [Connection] = []
    private var muted = 0, pinged = 0, answers = true, stopped = false

    init(_ hub: MemoryHub) throws {
        self.hub = hub
        #if canImport(Glibc)
        listening = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        listening = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let descriptor = listening
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 8) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        port = Int(UInt16(bigEndian: address.sin_port))
        guard ready else { throw ThalovantConnectionError("Could not listen on loopback.") }
        Thread.detachNewThread { [self] in
            while !lock.locked({ stopped }) {
                var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&waiting, 1, 50) > 0 else { continue }
                let accepted = accept(descriptor, nil, nil)
                guard accepted >= 0 else { continue }
                #if canImport(Darwin)
                var on: Int32 = 1
                setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                #endif
                let connection = Connection(accepted)
                let number = lock.locked { () -> Int in
                    connections.append(connection)
                    return connections.count
                }
                Thread.detachNewThread { self.serve(connection, number) }
            }
            close(descriptor)
        }
    }

    var pings: Int { lock.locked { pinged } }
    /// The connections of now carry nothing any more, and stay open.
    func mute() { lock.locked { muted = connections.count } }
    func ignorePings() { lock.locked { answers = false } }
    func stop() {
        for connection in lock.locked({ stopped = true; return connections }) { connection.hangUp() }
    }

    private func serve(_ connection: Connection, _ number: Int) {
        var head = Data()
        while head.suffix(4) != Data("\r\n\r\n".utf8) {
            guard let byte = read(connection, 1) else { return }
            head += byte
        }
        let key = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
            .dropFirst(18).trimmingCharacters(in: .whitespaces) ?? ""
        let accept = sha1(Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)).base64EncodedString()
        write(connection, number, Data(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
            + "Connection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n").utf8))
        let link = MemorySocket(hub: hub, transport: nil)
        link.resume()
        Task {
            while let message = try? await link.receive() {
                switch message {
                case .string(let text): write(connection, number, frame(1, Data(text.utf8)))
                case .data(let data): write(connection, number, frame(2, data))
                @unknown default: return
                }
            }
            connection.hangUp()
        }
        while let (opcode, payload) = readFrame(connection) {
            if lock.locked({ if opcode == 9 { pinged += 1 }; return number <= muted }) { continue }
            switch opcode {
            case 1: link.fromWire(.string(String(decoding: payload, as: UTF8.self)))
            case 2: link.fromWire(.data(payload))
            case 9: if lock.locked({ answers }) { write(connection, number, frame(10, payload)) }
            case 10: break
            default:
                if opcode == 8 { write(connection, number, frame(8, payload)) } else { XCTFail("a broken frame, opcode \(opcode)") }
                link.closeNow(0)
                connection.hangUp()
                return
            }
        }
        link.closeNow(0)
    }

    private func readFrame(_ connection: Connection) -> (UInt8, Data)? {
        guard let head = read(connection, 2) else { return nil }
        var length = Int(head[1] & 127)
        if length >= 126 {
            guard let more = read(connection, length == 126 ? 2 : 8) else { return nil }
            length = more.reduce(0) { $0 << 8 | Int($1) }
        }
        guard head[0] & 0x70 == 0, head[1] & 0x80 != 0, length < 1 << 20 else { return (255, Data()) }
        guard let mask = read(connection, 4), let masked = read(connection, length) else { return nil }
        return (head[0] & 15, Data(masked.enumerated().map { $0.element ^ mask[$0.offset & 3] }))
    }

    private func frame(_ opcode: UInt8, _ payload: Data) -> Data {
        var frame = Data([0x80 | opcode])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count < 1 << 16 {
            frame.append(126)
            frame.append(contentsOf: bigEndian(UInt16(payload.count)))
        } else {
            frame.append(127)
            frame.append(contentsOf: bigEndian(UInt64(payload.count)))
        }
        return frame + payload
    }

    private func read(_ connection: Connection, _ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count), have = 0
        while have < count {
            let got = bytes.withUnsafeMutableBytes { recv(connection.descriptor, $0.baseAddress! + have, count - have, 0) }
            guard got > 0 else { return nil }
            have += got
        }
        return Data(bytes)
    }

    private let writing = NSLock()
    private func write(_ connection: Connection, _ number: Int, _ data: Data) {
        guard lock.locked({ number > muted }) else { return }
        #if canImport(Glibc)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        writing.locked {
            var sent = 0
            while sent < data.count {
                let went = data.withUnsafeBytes { send(connection.descriptor, $0.baseAddress! + sent, data.count - sent, flags) }
                guard went > 0 else { return }
                sent += went
            }
        }
    }
}

private func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0) } }

/// For the answer to a WebSocket upgrade, which macOS checks.
private func sha1(_ message: Data) -> Data {
    func turn(_ x: UInt32, _ n: UInt32) -> UInt32 { x << n | x >> (32 - n) }
    var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
    var bytes = [UInt8](message) + [0x80]
    while bytes.count % 64 != 56 { bytes.append(0) }
    bytes += bigEndian(UInt64(message.count * 8))
    for block in stride(from: 0, to: bytes.count, by: 64) {
        var w: [UInt32] = []
        for i in stride(from: block, to: block + 64, by: 4) {
            w.append(bytes[i..<(i + 4)].reduce(0) { (word: UInt32, byte: UInt8) -> UInt32 in word << 8 | UInt32(byte) })
        }
        for i in 16..<80 { w.append(turn(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)) }
        var (a, b, c, d, e) = (h[0], h[1], h[2], h[3], h[4])
        for i in 0..<80 {
            let (f, k): (UInt32, UInt32)
            switch i / 20 {
            case 0: (f, k) = (b & c | ~b & d, 0x5A827999)
            case 1: (f, k) = (b ^ c ^ d, 0x6ED9EBA1)
            case 2: (f, k) = (b & c | b & d | c & d, 0x8F1BBCDC)
            default: (f, k) = (b ^ c ^ d, 0xCA62C1D6)
            }
            let next: UInt32 = turn(a, 5) &+ f &+ e &+ k &+ w[i]
            (a, b, c, d, e) = (next, a, turn(b, 30), c, d)
        }
        h = [h[0] &+ a, h[1] &+ b, h[2] &+ c, h[3] &+ d, h[4] &+ e]
    }
    return Data(h.flatMap { bigEndian($0) })
}
