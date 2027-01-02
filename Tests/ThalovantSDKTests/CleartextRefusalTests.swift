import Foundation
import XCTest

@testable import ThalovantSDK

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The access key travels in the URL's query, so a `ws://` hub that is not on
/// this machine is never dialed unless the caller says `allowCleartext: true`.
/// `wss://` and loopback `ws://` are as before.
final class CleartextRefusalTests: XCTestCase {
    private let authorization = "Y2xpZW50OkxFQUstQUNDRVNTLUtFWQ=="
    private let refusal = "Refusing ws:// to hub.example.com: the access key would travel unencrypted. "
        + "Use wss://, or set allowCleartext: true if you trust this network."

    private func makeIdentity(_ endpoint: String, password: String = "p") throws -> ThalovantIdentity {
        try ThalovantIdentity(json: [
            "access_key": "LEAK-ACCESS-KEY", "password": .string(password), "site_id": "site",
            "default_master": .string(endpoint),
        ])
    }

    private func assertRefused(
        _ endpoint: String, file: StaticString = #filePath, line: UInt = #line
    ) -> ThalovantConnectionError? {
        do {
            let url = try HiveWire.authorizedEndpoint(endpoint, authorization: authorization)
            XCTFail("\(endpoint) was not refused: \(url.host ?? "")", file: file, line: line)
            return nil
        } catch {
            let failure = error as? ThalovantConnectionError
            XCTAssertEqual(failure?.cleartextRefused, true, endpoint, file: file, line: line)
            // Still a plain connection error: `Kind` gains no case.
            XCTAssertEqual(failure?.kind, .other, endpoint, file: file, line: line)
            return failure
        }
    }

    // MARK: The proxy

    /// A proxy would read the key of a `ws://` link that never leaves this
    /// machine. Other links keep the system's settings.
    func testACleartextLinkToThisMachineTakesNoProxy() throws {
        for address in ["ws://localhost:8181/ws", "ws://LOCALHOST:8181/ws", "ws://127.0.0.1:8181", "ws://[::1]:8181"] {
            let url = try XCTUnwrap(URL(string: address))
            let proxies = URLSessionHiveSocket.configuration(for: url).connectionProxyDictionary
            XCTAssertEqual(proxies?.isEmpty, true, address)
        }
        let system = URLSessionConfiguration.ephemeral.connectionProxyDictionary
        for address in ["wss://localhost:8181/ws", "wss://hub.example.com/ws", "ws://hub.example.com/ws"] {
            let url = try XCTUnwrap(URL(string: address))
            let proxies = URLSessionHiveSocket.configuration(for: url).connectionProxyDictionary
            XCTAssertEqual(proxies == nil, system == nil, address)
        }
    }

    // MARK: The redirect

    /// The next address could be a plain `http://` one, with the key in it.
    func testARedirectOfTheUpgradeIsNotFollowed() throws {
        let transport = try HiveMindWSSTransport(identity: makeIdentity("wss://hub.example.com/ws"))
        let delegate = WebSocketOpenDelegate(transport: transport)
        let hub = try XCTUnwrap(URL(string: "https://hub.example.com/ws"))
        let elsewhere = try XCTUnwrap(URL(string: "http://elsewhere.example.com/?authorization=key"))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: hub, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": elsewhere.absoluteString]))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var answers: [URLRequest?] = []
        delegate.urlSession(
            session, task: session.dataTask(with: hub), willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: elsewhere), completionHandler: { answers.append($0) })
        XCTAssertEqual(answers.count, 1)
        XCTAssertNil(answers.first ?? nil)
    }

    // MARK: The address

    func testRefusesCleartextToAnotherMachineAndNamesOnlyTheHost() {
        let named: [(endpoint: String, host: String)] = [
            ("ws://hub.example.com/ws", "hub.example.com"),
            ("ws://hub.example.com:8181", "hub.example.com"),
            ("ws://192.168.1.20:8181/ws", "192.168.1.20"),
            ("ws://10.0.0.5", "10.0.0.5"),
            ("ws://128.0.0.1", "128.0.0.1"),
            ("ws://126.255.255.255", "126.255.255.255"),
            ("ws://localhost.example.com/ws", "localhost.example.com"),
            ("ws://127.0.0.1.example.com/ws", "127.0.0.1.example.com"),
            // A loopback name before the "@" is a login, not the host.
            ("ws://localhost@hub.example.com/ws", "hub.example.com"),
            ("ws://127.0.0.1:8181@hub.example.com/ws", "hub.example.com"),
            // Foundation gives an IPv6 host with or without its brackets, by
            // platform; the message never shows them.
            ("ws://[::2]:8181/ws", "::2"),
            ("ws://[fe80::1]/ws", "fe80::1"),
            ("ws://[2001:db8::1]:8181", "2001:db8::1"),
        ]
        for (endpoint, host) in named {
            XCTAssertEqual(
                assertRefused(endpoint)?.message,
                "Refusing ws:// to \(host): the access key would travel unencrypted. "
                    + "Use wss://, or set allowCleartext: true if you trust this network.",
                endpoint)
        }
    }

    func testTheRefusalCarriesNoKeyNoLoginAndNoQuery() {
        let endpoint = "ws://zoe:LEAK-LOGIN@hub.example.com:8181/ws?token=LEAK-QUERY&authorization=LEAK-OLD"
        do {
            _ = try HiveWire.authorizedEndpoint(endpoint, authorization: authorization)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual((error as? ThalovantConnectionError)?.message, refusal)
            for view in ["\(error)", String(describing: error), String(reflecting: error), error.localizedDescription] {
                for secret in ["LEAK", authorization, "token=", "authorization=", "zoe"] {
                    XCTAssertFalse(view.contains(secret), "\(secret) in \(view)")
                }
            }
        }
    }

    func testAHostThatWouldBreakALogLineIsShownWithoutIt() {
        let odd = ThalovantConnectionError.cleartextRefused(host: "hub\nexample.com\u{7} x")
        XCTAssertTrue(odd.cleartextRefused)
        XCTAssertTrue(odd.message.hasPrefix("Refusing ws:// to hub?example.com??x: "), odd.message)
        XCTAssertFalse(odd.message.contains("\n"))
        for none in [nil, ""] as [String?] {
            XCTAssertTrue(
                ThalovantConnectionError.cleartextRefused(host: none).message
                    .hasPrefix("Refusing ws:// to a hub with no host name: "))
        }
        // A name past a host name's length is cut, not printed whole.
        let long = ThalovantConnectionError.cleartextRefused(host: String(repeating: "a", count: 400))
        XCTAssertTrue(long.message.contains(String(repeating: "a", count: 253) + ":"))
        XCTAssertFalse(long.message.contains(String(repeating: "a", count: 254)))
    }

    func testLoopbackCleartextIsStillDialed() throws {
        for endpoint in [
            "ws://localhost", "ws://localhost:8181/ws", "ws://LOCALHOST/ws", "WS://localhost/ws",
            "ws://127.0.0.1:8181", "ws://127.8.9.10/ws", "ws://127.255.255.255", "ws://[::1]:8181/ws",
            "ws://[0:0:0:0:0:0:0:1]/ws",
        ] {
            let url = try HiveWire.authorizedEndpoint(endpoint, authorization: authorization)
            XCTAssertEqual(url.scheme?.lowercased(), "ws", endpoint)
            XCTAssertTrue(url.query?.contains("authorization=") ?? false, endpoint)
        }
    }

    func testWhatCountsAsThisMachine() {
        for host in [
            "localhost", "LocalHost", "127.0.0.1", "127.0.0.0", "127.1.2.3", "127.255.255.255",
            "::1", "[::1]", "0:0:0:0:0:0:0:1", "[0:0:0:0:0:0:0:1]", "0000::0001",
        ] {
            XCTAssertTrue(HiveWire.isLoopbackHost(host), host)
        }
        for host in [
            "", "localhost.", "a.localhost", "localhost.example.com", "example.com",
            "127.1", "127.0.1", "127.0.0.1.", "127.0.0.1.example.com", "127.0.0.256", "127.0.0.01", "127.0.0.+1",
            "127.0.0.-1", "127.0.0.1 ", "127.0.0.1.1", "0127.0.0.1", "128.0.0.1", "126.0.0.1", "1.127.0.0",
            "2130706433", "0x7f.0.0.1", "::", "::2", "[::2]", "::1:0", "::ffff:127.0.0.1", "::ffff:7f00:1", "::1%lo", "::1\u{0}", ":1",
            "0:0:0:0:0:0:0:0:1", "[::1", "::1]", "[]", "[localhost",
        ] {
            XCTAssertFalse(HiveWire.isLoopbackHost(host), host)
        }
        XCTAssertFalse(HiveWire.isLoopbackHost(nil))
    }

    func testAllowCleartextDialsAnyHost() throws {
        let url = try HiveWire.authorizedEndpoint(
            "ws://hub.example.com:8181/ws", authorization: authorization, allowCleartext: true)
        XCTAssertEqual(url.scheme, "ws")
        XCTAssertEqual(url.host, "hub.example.com")
        let sent = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "authorization" }?.value
        XCTAssertEqual(sent, authorization)
    }

    func testWssIsUnchangedWithOrWithoutTheOption() throws {
        for allow in [false, true] {
            let url = try HiveWire.authorizedEndpoint(
                "wss://hub.example.com/ws", authorization: authorization, allowCleartext: allow)
            XCTAssertEqual(url.scheme, "wss")
            XCTAssertEqual(url.host, "hub.example.com")
            XCTAssertTrue(url.query?.contains("authorization=") ?? false)
        }
    }

    func testAnotherSchemeIsRefusedAsBeforeWhateverTheOption() {
        for allow in [false, true] {
            XCTAssertThrowsError(
                try HiveWire.authorizedEndpoint("http://hub.example.com", authorization: "x", allowCleartext: allow)
            ) { error in
                let failure = error as? ThalovantConnectionError
                XCTAssertEqual(failure?.message, "WSS endpoint must start with ws:// or wss://.")
                XCTAssertEqual(failure?.cleartextRefused, false)
            }
        }
    }

    func testAnOrdinaryConnectionErrorIsNotACleartextRefusal() {
        XCTAssertFalse(ThalovantConnectionError("The link dropped.").cleartextRefused)
        XCTAssertFalse(ThalovantConnectionError("Refused.", kind: .refused).cleartextRefused)
        XCTAssertFalse(ThalovantConnectionError.clientKeyRejected(keyFolder: nil, otherKeyFolder: nil).cleartextRefused)
    }

    // MARK: The transport, the client and the session

    private func makeTransport(
        _ hub: MemoryHub, _ endpoint: String, allowCleartext: Bool = false
    ) throws -> HiveMindWSSTransport {
        HiveMindWSSTransport(
            identity: try makeIdentity(endpoint, password: hub.password), noiseStore: MemoryNoiseStore(),
            allowCleartext: allowCleartext, socketFactory: hub.factory, derivePSK: cheapPSK)
    }

    func testTheTransportRefusesBeforeAnySocketIsMade() async throws {
        let hub = MemoryHub()
        let transport = try makeTransport(hub, "ws://hub.example.com/ws")
        XCTAssertFalse(transport.allowCleartext)
        XCTAssertThrowsError(try transport.endpointURL()) { error in
            XCTAssertEqual((error as? ThalovantConnectionError)?.message, refusal)
        }
        do {
            try await transport.connect(timeout: 10)
            XCTFail("a ws:// hub on another machine was dialed")
        } catch let error as ThalovantConnectionError {
            XCTAssertTrue(error.cleartextRefused)
            XCTAssertEqual(error.kind, .other)
            XCTAssertEqual(error.message, refusal)
        }
        XCTAssertEqual(hub.attempts, 0)
        XCTAssertFalse(transport.connected)
        await transport.disconnect()
    }

    func testTheTransportDialsWhenTheCallerAllowsCleartext() async throws {
        let hub = MemoryHub()
        let transport = try makeTransport(hub, "ws://hub.example.com/ws", allowCleartext: true)
        XCTAssertTrue(transport.allowCleartext)
        XCTAssertEqual(try transport.endpointURL().host, "hub.example.com")
        try await transport.connect(timeout: 10)
        XCTAssertEqual(hub.attempts, 1)
        await transport.disconnect()
    }

    func testTheTransportDialsLoopbackCleartextWithoutTheOption() async throws {
        let hub = MemoryHub()
        let transport = try makeTransport(hub, "ws://127.0.0.1:8181/ws")
        try await transport.connect(timeout: 10)
        XCTAssertEqual(hub.attempts, 1)
        await transport.disconnect()
    }

    func testTheClientPassesTheOptionToItsTransport() throws {
        let identity = try makeIdentity("ws://hub.example.com/ws")
        // No dial: a client connects when asked to.
        let strict = try ThalovantClient(identity: identity, noiseStore: MemoryNoiseStore())
        let strictTransport = try XCTUnwrap(strict.transport as? HiveMindWSSTransport)
        XCTAssertFalse(strictTransport.allowCleartext)
        XCTAssertThrowsError(try strictTransport.endpointURL()) { error in
            XCTAssertEqual((error as? ThalovantConnectionError)?.cleartextRefused, true)
        }
        let trusting = try ThalovantClient(identity: identity, noiseStore: MemoryNoiseStore(), allowCleartext: true)
        let trustingTransport = try XCTUnwrap(trusting.transport as? HiveMindWSSTransport)
        XCTAssertTrue(trustingTransport.allowCleartext)
        XCTAssertEqual(try trustingTransport.endpointURL().host, "hub.example.com")
    }

    func testRunThrowsTheRefusalAtOnceInsteadOfRetrying() async throws {
        let hub = MemoryHub()
        let store = MemoryNoiseStore()
        let identity = try makeIdentity("ws://hub.example.com/ws", password: hub.password)
        let lines = Lines()
        // A minute between attempts: a run() that retried would not end here.
        let session = HubSession(
            connect: {
                let transport = HiveMindWSSTransport(
                    identity: identity, noiseStore: store, socketFactory: hub.factory, derivePSK: cheapPSK)
                let client = ThalovantClient(identity: identity, transport: transport)
                do {
                    try await client.connect(timeout: 10)
                } catch {
                    await client.close()
                    throw error
                }
                return client
            }, policy: try HubSessionPolicy(retrySeconds: 60, retryCeilingSeconds: 120), warm: false,
            debugLog: { lines.add($0) })
        do {
            let ended: Bool? = try await firstWithin(5) { () -> Bool in
                try await session.run()
                return true
            }
            XCTFail(ended == nil ? "run() kept retrying a hub it will never dial" : "run() returned")
        } catch let error as ThalovantConnectionError {
            XCTAssertTrue(error.cleartextRefused)
            XCTAssertEqual(error.message, refusal)
        }
        XCTAssertEqual(hub.attempts, 0)
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("hub link: not dialed (Refusing ws:// to hub.example.com") }, "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.contains("LEAK") })
        await session.close()
    }

    func testASessionRefusesByDefaultOnEveryCallAndTakesTheOption() async throws {
        let identity = try makeIdentity("ws://hub.example.com/ws")
        // The SDK's own dial: refused before a socket, so nothing goes out.
        let strict = HubSession(identity: identity, noiseStore: MemoryNoiseStore())
        for _ in 0..<2 {
            do {
                try await strict.connect()
                XCTFail("a ws:// hub on another machine was dialed")
            } catch let error as ThalovantConnectionError {
                XCTAssertTrue(error.cleartextRefused)
            }
        }
        await strict.close()
        // Builds, and is not dialed here: the option reaches the clients it
        // makes (`testTheClientPassesTheOptionToItsTransport`).
        let trusting = HubSession(identity: identity, noiseStore: MemoryNoiseStore(), allowCleartext: true)
        XCTAssertFalse(trusting.held)
        await trusting.close()
    }

    func testAQuestionDoesNotWaitForAHubThatIsNeverDialed() {
        XCTAssertFalse(questionWorthWaitingFor(ThalovantConnectionError.cleartextRefused(host: "hub.example.com")))
        XCTAssertTrue(questionWorthWaitingFor(ThalovantConnectionError("The link dropped.")))
    }

    func testDoctorSaysWhyTheHubIsNotDialed() async throws {
        let client = try ThalovantClient(
            identity: try makeIdentity("ws://hub.example.com/ws"), noiseStore: MemoryNoiseStore())
        let report = try await client.doctor()
        let check = try XCTUnwrap(report.checks.first { $0.name == "connect" })
        XCTAssertFalse(check.ok)
        XCTAssertEqual(check.detail, refusal)
        await client.close()
    }
}

/// The debug lines a session wrote.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }
    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}
