import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension NSLock {
    /// Runs `body` while holding the lock. Safe to call from async contexts
    /// because the lock is only held inside this synchronous helper.
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

/// Precompiled matcher for an `authorization=<value>` query parameter — the
/// value is the base64 access-key credential the WSS transport puts on the
/// connection URL. `nil` only if the literal pattern fails to compile.
private let authorizationQueryRegex = try? NSRegularExpression(
    pattern: "(authorization=)[^&\\s\"']*",
    options: [.caseInsensitive]
)

/// Redacts the value of any `authorization=` query parameter in `text`,
/// preserving the surrounding message (scheme, host, path, other parameters).
/// A pure string transform, so it behaves identically on every platform.
func redactingAuthorizationQuery(_ text: String) -> String {
    guard let regex = authorizationQueryRegex else { return text }
    return regex.stringByReplacingMatches(
        in: text,
        options: [],
        range: NSRange(text.startIndex..., in: text),
        withTemplate: "$1<redacted>"
    )
}

/// Human-facing description of a transport error that never leaks the
/// connection URL. `URLSession` surfaces failures as `NSError`s that embed the
/// failing request URL under `NSErrorFailingURLKey`, and that URL carries
/// `?authorization=base64("<user agent>:<access key>")` in its query — so
/// `String(describing:)` / `\(error)` would expose the access key. Take only
/// the localized failure reason (which omits the URL) and scrub any
/// authorization query that still slips through, as a final guard.
func safeTransportErrorMessage(_ error: Error) -> String {
    redactingAuthorizationQuery(error.localizedDescription)
}

/// One-shot async gate shared by connection waiters. Opening or failing the
/// gate settles every waiter. Cancellation and deadlines affect only that
/// waiter's registration; they never overwrite another task's continuation.
final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var continuations: [UUID: CheckedContinuation<Void, Error>] = [:]

    func open() { settle(.success(())) }
    func fail(_ error: Error) { settle(.failure(error)) }

    var isOpen: Bool {
        lock.locked {
            if case .success = result { return true }
            return false
        }
    }

    var waiterCount: Int { lock.locked { continuations.count } }

    private func settle(_ outcome: Result<Void, Error>) {
        let waiters = lock.locked { () -> [CheckedContinuation<Void, Error>] in
            guard result == nil else { return [] }
            result = outcome
            let waiters = Array(continuations.values)
            continuations.removeAll()
            return waiters
        }
        for waiter in waiters { waiter.resume(with: outcome) }
    }

    private func finishWaiter(_ id: UUID, with outcome: Result<Void, Error>) {
        let waiter = lock.locked { continuations.removeValue(forKey: id) }
        waiter?.resume(with: outcome)
    }

    func wait(timeout: TimeInterval?, timeoutError: Error?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                let immediate = lock.locked { () -> Result<Void, Error>? in
                    // Covers cancellation before registration, including a
                    // cancellation handler that ran before taking this lock.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if let result { return result }
                    continuations[id] = waiter
                    return nil
                }
                if let immediate {
                    waiter.resume(with: immediate)
                    return
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                        self?.finishWaiter(id, with: timeoutError.map { .failure($0) } ?? .success(()))
                    }
                }
            }
        } onCancel: {
            self.finishWaiter(id, with: .failure(CancellationError()))
        }
    }
}

/// The life of one connection attempt: its handshake, what the hub made of it,
/// and how it ended.
///
/// The end of the handshake on this side does not say the hub accepted it.
/// After XX this side has only written its last message, which shows the hub
/// this client's key: a hub that accepts it says nothing, and one that refuses
/// it closes. So the hub's verdict is kept here, one per connection and settled
/// once (`judged`): the hub is known to hold the session (`held`), or the
/// connection ended first. Whoever waits holds this object from before its
/// write, so a redial or a disconnect that moves the transport on changes
/// neither what it is told nor when it is woken.
///
/// A hub refuses credentials in ways that look like a drop -- it closes the
/// socket during the handshake, or right after it -- so a close is read by its
/// code and by when it happened (`closeRefuses`). A transport may learn the
/// code after it learns of the close (URLSession does), so a late code still
/// fills in one that was not known, and the close's own time is kept.
final class LinkLifetime: @unchecked Sendable {
    /// The close codes a hub turns credentials away with: 1005 -- a close with
    /// no status at all, which is what a hub sends for an access key it does
    /// not know and after a Noise abort -- 1000, and 1008 for a malformed
    /// authorization. Anything else (1001, 1006, 1011, 1013, a socket that
    /// ended without a close frame) is the hub's trouble or the network's.
    static let refusalCloseCodes: Set<Int> = [1000, 1005, 1008]
    /// How long after the handshake a close is still the hub's answer to it.
    static let refusalSettleMs = 750
    /// How late a transport may learn a close's code and still have it count.
    static let closeCodeGraceMs = 250

    /// The longest a send or a health check waits for the hub's verdict, in
    /// seconds: the settle window, and ten seconds for a socket to hand over a
    /// close it has begun to answer. A link that ends without a code just before
    /// has `closeCodeGraceMs` more. Reaching it is an error, never acceptance.
    static let verdictWaitLimit = TimeInterval(refusalSettleMs) / 1000 + 10

    /// Whether a close is the hub refusing the credentials rather than a drop.
    ///
    /// `code` is the RFC 6455 close code, nil when the socket ended without
    /// one. `closedAfterHandshakeMs` is when the close happened, counted from
    /// the end of the handshake, or nil for a close during it: its own time
    /// decides, not when the code was learnt. `codeLateMs` is how long after
    /// the close the code became known. `afterAuthenticatedFrame` is whether
    /// the hub had sent a frame that decrypted under the session's keys before
    /// it closed: a hub refuses a key before it sends anything, so after one
    /// it had accepted the credentials, and the close is a drop.
    static func closeRefuses(
        code: Int?, closedAfterHandshakeMs: Int?, codeLateMs: Int = 0, afterAuthenticatedFrame: Bool = false
    ) -> Bool {
        if afterAuthenticatedFrame { return false }
        guard let code, refusalCloseCodes.contains(code), codeLateMs <= closeCodeGraceMs else { return false }
        return closedAfterHandshakeMs.map { $0 <= refusalSettleMs } ?? true
    }

    /// Opens when the connection ends.
    let ended = AsyncGate()
    /// Opens once a close code is known, which can be a moment after `ended`.
    let coded = AsyncGate()
    /// Opens once the hub's verdict is in: it holds the session, or the
    /// connection ended before that was known.
    let judged = AsyncGate()
    private let lock = NSLock()
    private var isHeld = false
    private var endedHere = false, hungUp = false
    private var handshakeAt: TimeInterval?
    private var endedAt: TimeInterval?
    private var code: Int?
    private var codeAt: TimeInterval?
    private var chosen: String?
    private var heardFromHub = false
    private var noiseDone = false
    /// The folder this attempt's client key is in, and the other likely one
    /// for the same identity, for the error when the hub refuses that key.
    let keyFolder: String?
    let otherKeyFolder: String?

    init(keyFolder: String? = nil, otherKeyFolder: String? = nil) {
        self.keyFolder = keyFolder
        self.otherKeyFolder = otherKeyFolder
    }

    /// When the handshake completed, on the monotonic clock; nil until then.
    var handshakeTime: TimeInterval? { lock.locked { handshakeAt } }
    /// The Noise pattern this attempt chose, once it chose one.
    var pattern: String? {
        get { lock.locked { chosen } }
        set { lock.locked { chosen = newValue } }
    }
    /// The WebSocket close code, when the hub sent one.
    var closeCode: Int? { lock.locked { code } }
    /// Whether the connection ended the way a hub refuses credentials: a
    /// refusal code, during the handshake or within the settle window after
    /// it, before the hub sent anything that decrypted, and learnt within the
    /// grace.
    var refused: Bool { lock.locked { refusedLocked } }

    private var refusedLocked: Bool { closedRefusingLocked(code: code) }

    /// Whether this connection ended as a refusal, had its close code been `code`.
    private func closedRefusingLocked(code: Int?) -> Bool {
        guard let endedAt else { return false }
        var after = handshakeAt.map { Int(((endedAt - $0) * 1000).rounded(.down)) }
        // While the verdict is out, nobody has yet found the link open past the
        // window, so this close was on the socket inside it, however late a
        // busy program let the reader have it. The order of events decides, not
        // when this side came to look.
        if !isHeld { after = after.map { min($0, Self.refusalSettleMs) } }
        let late = codeAt.map { Int((($0 - endedAt) * 1000).rounded(.down)) } ?? 0
        return Self.closeRefuses(
            code: code, closedAfterHandshakeMs: after, codeLateMs: late, afterAuthenticatedFrame: heardFromHub)
    }

    /// Whether the hub is known to hold the session: the handshake was KK, the
    /// hub sent a frame that decrypted, or the link outlived the settle window.
    /// It stays true after the connection ends.
    var held: Bool { lock.locked { isHeld } }
    /// Whether the handshake is over on this side and the hub's verdict is out.
    var undecided: Bool { lock.locked { handshakeAt != nil && !isHeld && endedAt == nil } }

    /// Notes that the hub holds the session. Nothing changes once it ended.
    func hold() {
        let first = lock.locked { () -> Bool in
            guard !isHeld, endedAt == nil else { return false }
            isHeld = true
            return true
        }
        if first { judged.open() }
    }

    /// Waits for the hub's verdict, at most `verdictWaitLimit`, and returns
    /// the refusal when that is what it was. Nil says nothing more than that:
    /// read `held`. Throws `CancellationError` when the task is cancelled
    /// first; a refusal already read is returned all the same.
    func awaitVerdict() async throws -> ThalovantConnectionError? {
        if !judged.isOpen {
            do { try await judged.wait(timeout: Self.verdictWaitLimit, timeoutError: nil) } catch {
                guard refused else { throw error }
            }
        }
        // Only a close that a refusal code would make a refusal is worth
        // waiting for a late code.
        guard lock.locked({ closedRefusingLocked(code: code ?? 1005) }) else { return nil }
        await awaitLateCode()
        if refused { return refusalAfterHandshake() }
        try Task.checkCancellation()
        return nil
    }

    /// Whether the hub refused this client's own key: a refusal as an XX
    /// handshake ended, with nothing from the hub in between. A hub pins the
    /// first static key a connection presents and aborts on any other, and XX
    /// is where it sees the key. After KK -- which the hub could only complete
    /// with the key it pinned -- the same close is a plain refusal.
    var clientKeyRejected: Bool {
        lock.locked { refusedLocked && (handshakeAt != nil || noiseDone) && chosen?.hasPrefix("XX") == true }
    }

    /// Notes that this side's Noise handshake completed: from here the hub has
    /// seen this client's key, even before the HELLO that follows goes out.
    func completeNoise() { lock.locked { noiseDone = true } }

    /// Whether this side's Noise handshake completed.
    var noiseCompleted: Bool { lock.locked { noiseDone } }

    /// Notes that a frame from the hub decrypted under this session's keys:
    /// the hub accepted the credentials, and no later close is a refusal.
    func heardAuthenticatedFrame() {
        let holds = lock.locked { () -> Bool in
            if handshakeAt != nil { heardFromHub = true }
            return heardFromHub
        }
        if holds { hold() }
    }

    /// The error for a link the hub closed right after its handshake, as a
    /// refusal: the hub refusing this client's key after XX, a plain refusal
    /// otherwise.
    func refusalAfterHandshake() -> ThalovantConnectionError {
        guard clientKeyRejected else {
            return ThalovantConnectionError(
                "The hub closed the link right after the handshake: it does not accept these credentials, or not yet.",
                kind: .refused)
        }
        return .clientKeyRejected(keyFolder: keyFolder, otherKeyFolder: otherKeyFolder)
    }

    /// Notes the end of the handshake. After KK that is the hub's verdict too:
    /// it could write its answer only with the key it pinned for this client.
    func completeHandshake(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let paired = lock.locked { () -> Bool in
            if handshakeAt == nil { handshakeAt = now }
            return chosen?.hasPrefix("KK") == true
        }
        if paired { hold() }
    }

    /// Ends the connection. The first call decides when; a close code learnt
    /// later -- the delegate can report it after the read already failed --
    /// fills in one that was not known.
    @discardableResult
    func end(closeCode: Int?, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let (first, learnt) = lock.locked { () -> (Bool, Bool) in
            let known = closeCode.flatMap { $0 == 0 ? nil : $0 }
            if endedAt != nil {
                guard code == nil, let known else { return (false, false) }
                code = known
                codeAt = now
                return (false, true)
            }
            endedAt = now
            code = known
            codeAt = known == nil ? nil : now
            return (true, known != nil)
        }
        if learnt { coded.open() }
        if first { ended.open(); judged.open() }
        return first
    }

    /// Ends the connection from this side. `closeCode` is the hub's, when its
    /// close was already on the socket; no other will be learnt. One the hub
    /// ended first keeps its grace for a late code.
    func endHere(closeCode: Int?) {
        lock.locked { if endedAt == nil { endedHere = true } }
        if end(closeCode: closeCode) { coded.open() }
    }

    /// Notes that the caller is closing this connection, while it is still up:
    /// that ends a wait on it without an error. It is kept with the connection,
    /// so closing another one says nothing about this one.
    func callerHangsUp() { lock.locked { if endedAt == nil { hungUp = true } } }
    var callerHungUp: Bool { lock.locked { hungUp } }
    /// Whether this side ended the connection.
    var closedHere: Bool { lock.locked { endedHere } }

    /// When the connection ended without a code, waits for one until the
    /// grace after the close is up.
    func awaitLateCode() async {
        let deadline = lock.locked { () -> TimeInterval? in
            guard code == nil, let endedAt else { return nil }
            return endedAt + TimeInterval(Self.closeCodeGraceMs) / 1000
        }
        guard let deadline else { return }
        try? await coded.wait(timeout: max(0, deadline - ProcessInfo.processInfo.systemUptime), timeoutError: nil)
    }
}

/// Writes one fire-and-forget frame, then returns once the hub is known to hold
/// the session it went out on.
///
/// `link` is the session the caller connected; `write` names the one it really
/// wrote on. It is taken hold of there and asked here: the write can finish,
/// the hub's refusal be read, and the transport move on to another session, all
/// before this looks again. The frame goes out before the wait, so a hub that
/// accepts gets it without delay, and it is never written a second time.
///
/// Throws the refusal when the hub closed the session as one, also when that
/// close won the race and the write itself failed, and a connection error when
/// the session ended otherwise, or the verdict did not come, before the hub was
/// known to hold it. `hungUp` says whether it was the caller who closed that
/// session: then the frame was written and the caller ended the wait, which is
/// no error, unless the hub had refused by then. A write that fails keeps its own
/// error when no refusal explains it, also when the task is cancelled meanwhile.
func sendConfirmed(
    on link: LinkLifetime?, hungUp: (LinkLifetime) -> Bool,
    write: (_ onLink: (LinkLifetime) -> Void) async throws -> Void
) async throws {
    var link = link
    do {
        try await write { link = $0 }
    } catch let error as ThalovantConnectionError where error.kind == .other {
        if let refusal = try? await link?.awaitVerdict() { throw refusal }
        throw error
    }
    // A transport that cannot tell is not waited on.
    guard let link, !link.held else { return }
    if let refusal = try await link.awaitVerdict() { throw refusal }
    if link.held || hungUp(link) { return }
    throw ThalovantConnectionError(
        link.ended.isOpen
            ? "The hub link closed right after the handshake, before the hub had confirmed the session; the message may not have reached the hub."
            : "The hub did not confirm the session in time; the message may not have reached the hub.")
}

/// The socket a WSS transport speaks through: URLSession's WebSocket in
/// production, and an in-memory hub in the test suite, so the handshake, its
/// retry and its failures run through the real transport either way.
protocol HiveSocket: AnyObject {
    func resume()
    func receive() async throws -> URLSessionWebSocketTask.Message
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    /// Sends a ping, between two frames of whatever is being sent. `done` is
    /// called when its answer came, or with the error when it cannot come.
    func ping(_ done: @escaping @Sendable (Error?) -> Void)
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    /// The close code the peer sent, when it is known yet.
    var peerCloseCode: Int? { get }
    /// The HTTP status the server answered the WebSocket upgrade with, when it
    /// refused it; nil for a socket that opened, or when nothing answered.
    var upgradeStatus: Int? { get }
    /// Returns once everything the socket has already taken in was handed to
    /// whoever waits for it.
    func handOver() async
}

extension HiveSocket {
    func handOver() async {}
}

/// Builds a socket for a URL, and the session to invalidate with it.
typealias HiveSocketFactory = (URL, HiveMindWSSTransport) -> (any HiveSocket, URLSession?)

/// URLSession's WebSocket, as a `HiveSocket`.
final class URLSessionHiveSocket: HiveSocket, @unchecked Sendable {
    let task: URLSessionWebSocketTask
    /// The queue the session calls back on, in order: received frames, errors
    /// and the close.
    private let callbacks: OperationQueue?
    init(task: URLSessionWebSocketTask, callbacks: OperationQueue? = nil) {
        self.task = task
        self.callbacks = callbacks
    }
    func resume() { task.resume() }
    func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
    func send(_ message: URLSessionWebSocketTask.Message) async throws { try await task.send(message) }
    func ping(_ done: @escaping @Sendable (Error?) -> Void) { task.sendPing(pongReceiveHandler: done) }
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        task.cancel(with: closeCode, reason: reason)
    }
    var peerCloseCode: Int? {
        let raw = task.closeCode.rawValue
        return raw == 0 ? nil : raw
    }
    var upgradeStatus: Int? {
        guard let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 else { return nil }
        return status
    }
    func handOver() async {
        guard let callbacks else { return }
        await withCheckedContinuation { turn in callbacks.addOperation { turn.resume() } }
    }

    /// `ws://` to this machine is allowed because the access key does not leave
    /// it, so that link takes no proxy from the system's settings. Every other
    /// link follows them.
    static func configuration(for url: URL) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        if url.scheme?.lowercased() == "ws", HiveWire.isLoopbackHost(url.host) {
            configuration.connectionProxyDictionary = [:]
        }
        return configuration
    }

    /// The production factory: a session of its own per socket, whose
    /// delegate reports the socket opening and closing to the transport.
    static let factory: HiveSocketFactory = { url, transport in
        let delegate = WebSocketOpenDelegate(transport: transport)
        let session = URLSession(configuration: configuration(for: url), delegate: delegate, delegateQueue: nil)
        let socket = URLSessionHiveSocket(task: session.webSocketTask(with: url), callbacks: session.delegateQueue)
        delegate.socket = socket
        return (socket, session)
    }
}

/// A failed KK attempt: the next one uses XX.
private struct KKAttemptRefused: Error {
    let refusal: ThalovantConnectionError
}

/// The slice of a data-plane transport that `ThalovantClient` drives: connect,
/// emit a bus event, observe bus events. `HiveMindWSSTransport` is the
/// production implementation; the test suite substitutes an in-memory hub so
/// the client's request/reply paths run without a network.
protocol HiveMindBusTransport: AnyObject, Sendable {
    var connected: Bool { get }
    var handshakeComplete: Bool { get }
    var connectionInfo: ThalovantConnectionInfo { get }
    var supportsHiveMessages: Bool { get }
    /// Calls `hook` as each dial from now on begins; it must not call back.
    func onDial(_ hook: @escaping @Sendable () -> Void)
    func addMessageHandler(_ handler: @escaping (HiveMessage) -> Void) -> UUID
    func removeMessageHandler(_ id: UUID)
    func sendHiveFrame(_ message: HiveMessage) async throws
    func connect(timeout: TimeInterval) async throws
    func disconnect() async
    func addBusHandler(_ handler: @escaping (JSONObject) -> Void) -> UUID
    func removeBusHandler(_ id: UUID)
    func emitBus(type: String, data: JSONObject, context: JSONObject) async throws
    /// `emitBus` and `sendHiveFrame` that only write, naming to `onLink` the
    /// connection they write on; `sendConfirmed` waits for the hub's verdict.
    func emitBus(type: String, data: JSONObject, context: JSONObject, onLink: (LinkLifetime) -> Void) async throws
    func sendHiveFrame(_ message: HiveMessage, onLink: (LinkLifetime) -> Void) async throws
    /// The most recent established connection, ended or not; nil before the
    /// first handshake, and for a transport that cannot tell.
    var lifetime: LinkLifetime? { get }
}

extension HiveMindBusTransport {
    func onDial(_ hook: @escaping @Sendable () -> Void) {}
    var lifetime: LinkLifetime? { nil }
    var connected: Bool { false }
    var handshakeComplete: Bool { connected }
    var connectionInfo: ThalovantConnectionInfo { ThalovantConnectionInfo(phase: connected && handshakeComplete ? "ready" : "idle") }
    var supportsHiveMessages: Bool { false }
    func addMessageHandler(_ handler: @escaping (HiveMessage) -> Void) -> UUID { UUID() }
    func removeMessageHandler(_ id: UUID) {}
    func sendHiveFrame(_ message: HiveMessage) async throws { throw ThalovantRuntimeError("This transport does not support HiveMind query frames.") }
    func emitBus(type: String, data: JSONObject, context: JSONObject, onLink: (LinkLifetime) -> Void) async throws {
        try await emitBus(type: type, data: data, context: context)
    }
    func sendHiveFrame(_ message: HiveMessage, onLink: (LinkLifetime) -> Void) async throws {
        try await sendHiveFrame(message)
    }
}

/// WSS data-plane transport for the HiveMind runtime, backed by
/// `URLSessionWebSocketTask`.
///
/// HiveMind v3 WSS transport: authenticated Noise XXpsk2 / KKpsk0 with
/// X25519, AES256-GCM and the exact Argon2id password derivation. Runtime
/// messages use ordered encrypted binary frames; legacy downgrade is rejected.
public final class HiveMindWSSTransport: NSObject, HiveMindBusTransport, @unchecked Sendable {
    var supportsHiveMessages: Bool { true }
    var connectionInfo: ThalovantConnectionInfo {
        lock.locked { ThalovantConnectionInfo(phase: lastErrorMessage != nil ? "error" : handshakeCompleteFlag && connectedFlag ? "ready" : connectedFlag ? "handshake" : "idle",
            lastError: lastErrorMessage == nil ? nil : "HiveMind WSS connection failed.") }
    }
    func sendHiveFrame(_ message: HiveMessage) async throws { try await write(message) }
    func sendHiveFrame(_ message: HiveMessage, onLink: (LinkLifetime) -> Void) async throws {
        try await write(message, onLink: onLink)
    }

    public let identity: ThalovantIdentity
    public let userAgent: String
    /// Whether this transport may dial a `ws://` hub that is not on this
    /// machine. False by default: the access key travels in the URL, and over
    /// `ws://` anybody on the path reads it. Set it only on a network you
    /// trust; `wss://` and loopback `ws://` never need it.
    public let allowCleartext: Bool

    private let lock = NSLock()
    private var socket: (any HiveSocket)?
    private var session: URLSession?
    private let noiseStore: any ThalovantNoiseStore
    private let makeSocket: HiveSocketFactory
    private let derivePSK: (String, String) throws -> Data
    private var negotiator: NoiseNegotiator?
    private var writer = NoiseSocketWriter()
    private var connectedFlag = false
    private var handshakeCompleteFlag = false
    private var lastErrorMessage: String?
    private var openGate = AsyncGate()
    private var handshakeGate = AsyncGate()
    private var busHandlers: [UUID: (JSONObject) -> Void] = [:]
    private var messageHandlers: [UUID: (HiveMessage) -> Void] = [:]
    private var dialHook: (@Sendable () -> Void)?
    private let pingTimes: PingTimes
    /// Pings the hub while the current link is up.
    private var pinging: Task<Void, Never>?
    /// The current (or last) connection attempt.
    private var currentLifetime: LinkLifetime?
    /// The socket that carried the last connection to end, and its lifetime:
    /// the delegate can report a close code after the read already failed.
    /// Held strongly: the delegate knows the socket only weakly, and a socket
    /// nobody held would be gone before its late code arrived.
    private var retiredSocket: (any HiveSocket)?
    private var retiredLifetime: LinkLifetime?

    var lifetime: LinkLifetime? { lock.locked { currentLifetime } }
    var pinger: Task<Void, Never>? { lock.locked { pinging } }

    /// A transport for `identity`'s WSS endpoint.
    ///
    /// `allowCleartext` lets it dial a `ws://` endpoint that is not on this
    /// machine; without it `connect()` and `endpointURL()` refuse one with a
    /// `ThalovantConnectionError` whose `cleartextRefused` is set, before any
    /// socket opens.
    public convenience init(identity: ThalovantIdentity, userAgent: String = defaultThalovantUserAgent,
                            noiseStore: (any ThalovantNoiseStore)? = nil, allowCleartext: Bool = false) {
        self.init(identity: identity, userAgent: userAgent, noiseStore: noiseStore,
                  allowCleartext: allowCleartext,
                  socketFactory: URLSessionHiveSocket.factory, derivePSK: noisePSK)
    }

    /// A transport over sockets `socketFactory` builds; the test suite's
    /// in-memory hub is one.
    init(identity: ThalovantIdentity, userAgent: String = defaultThalovantUserAgent,
         noiseStore: (any ThalovantNoiseStore)?, allowCleartext: Bool = false,
         socketFactory: @escaping HiveSocketFactory,
         pingTimes: PingTimes = PingTimes(), derivePSK: @escaping (String, String) throws -> Data) {
        self.identity = identity
        self.userAgent = userAgent
        self.allowCleartext = allowCleartext
        self.noiseStore = noiseStore ?? ThalovantFileNoiseStore(identityScope: identity.accessKey)
        self.makeSocket = socketFactory
        self.pingTimes = pingTimes
        self.derivePSK = derivePSK
    }

    /// Whether the socket is open. It says nothing about the hub's side of the
    /// handshake: see `confirmed`.
    public var connected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connectedFlag
    }

    /// Whether this side has finished the handshake. After an XX handshake (the
    /// first connection with a key, or a key the hub has not pinned) that is
    /// before the hub has judged this client's key, and a hub that refuses it
    /// closes the link a moment later: see `confirmed`.
    public var handshakeComplete: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handshakeCompleteFlag
    }

    /// Whether the link is up and the hub is known to hold the session: the
    /// handshake was KK, the hub has sent a frame under the session's keys, or
    /// the link was still open 750 ms after the handshake. False right after an
    /// XX handshake, while the hub may still refuse it by closing.
    public var confirmed: Bool {
        lock.locked { connectedFlag && handshakeCompleteFlag && currentLifetime?.held == true }
    }

    #if DEBUG
    private var applicationWriteBarrier: (@Sendable () async throws -> Void)?
    /// Pause one application write after admission for the independent loopback peer fixture.
    @_spi(Testing) public func _setNextApplicationWriteBarrier(_ barrier: @escaping @Sendable () async throws -> Void) {
        lock.locked { applicationWriteBarrier = barrier }
    }
    /// Loopback-test barrier: callers admitted to this socket's pending handshake.
    /// This test SPI is absent from release builds.
    @_spi(Testing) public var _pendingConnectHandshakeWaiters: Int {
        lock.locked { handshakeGate.waiterCount }
    }
    #endif

    public var lastError: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastErrorMessage
    }

    var authorization: String {
        HiveWire.authorization(userAgent: userAgent, accessKey: identity.accessKey)
    }

    /// The fully authorized WSS URL for this identity.
    ///
    /// Throws a `ThalovantConnectionError` with `cleartextRefused` set for a
    /// `ws://` endpoint that is not on this machine, unless `allowCleartext`.
    public func endpointURL() throws -> URL {
        guard let endpoint = identity.endpointFor(.wss) else {
            throw ThalovantConnectionError("The identity does not include a WSS endpoint.")
        }
        return try HiveWire.authorizedEndpoint(endpoint, authorization: authorization, allowCleartext: allowCleartext)
    }

    // MARK: Event registration

    @discardableResult
    public func addBusHandler(_ handler: @escaping (JSONObject) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        busHandlers[id] = handler
        lock.unlock()
        return id
    }

    public func removeBusHandler(_ id: UUID) {
        lock.lock()
        busHandlers.removeValue(forKey: id)
        lock.unlock()
    }

    @discardableResult
    func addMessageHandler(_ handler: @escaping (HiveMessage) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        messageHandlers[id] = handler
        lock.unlock()
        return id
    }

    func removeMessageHandler(_ id: UUID) {
        lock.lock()
        messageHandlers.removeValue(forKey: id)
        lock.unlock()
    }

    // MARK: Lifecycle

    func onDial(_ hook: @escaping @Sendable () -> Void) { lock.locked { dialHook = hook } }

    /// Connects and authenticates.
    ///
    /// A KK attempt that fails -- its answer does not authenticate, or the hub
    /// closes during it with a refusal code, which is what a hub does when it
    /// cannot read a KK first message -- is followed at once, inside this call,
    /// by one XX attempt, whose outcome is the connect's: a KK failure means
    /// the password or the hub's key is not what was pinned, and only XX says
    /// which. The XX attempt is not a downgrade: the pinned key is still
    /// checked when it completes. A refusal throws `ThalovantConnectionError`
    /// of kind `.refused`, a hub whose key is not the pinned one of kind
    /// `.keyChanged`.
    public func connect(timeout: TimeInterval = 6) async throws {
        try validateRuntimeTimeout(timeout)
        try Task.checkCancellation()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        do {
            try await connectAttempt(deadline: deadline, preferXX: false)
        } catch is KKAttemptRefused {
            do {
                try await connectAttempt(deadline: deadline, preferXX: true)
            } catch let failed as KKAttemptRefused {
                throw failed.refusal
            }
        }
    }

    private func connectAttempt(deadline: TimeInterval, preferXX: Bool) async throws {
        let url = try endpointURL()
        let setup = lock.locked { () -> (any HiveSocket, AsyncGate, AsyncGate, LinkLifetime, Bool)? in
            if connectedFlag && handshakeCompleteFlag { return nil }
            if let socket, let attempt = currentLifetime { return (socket, openGate, handshakeGate, attempt, false) }
            dialHook?()
            negotiator = NoiseNegotiator(identity: identity, store: noiseStore, derive: derivePSK, preferXX: preferXX)
            writer = NoiseSocketWriter()
            openGate = AsyncGate(); handshakeGate = AsyncGate()
            handshakeCompleteFlag = false; lastErrorMessage = nil
            let folders = noiseKeyFolders(noiseStore)
            let attempt = LinkLifetime(keyFolder: folders.used, otherKeyFolder: folders.other)
            let (socket, session) = makeSocket(url, self)
            self.session = session; self.socket = socket; currentLifetime = attempt
            return (socket, openGate, handshakeGate, attempt, true)
        }
        guard let (socket, open, handshake, attempt, startsAttempt) = setup else { return }
        if startsAttempt {
            socket.resume()
            startReceiveLoop(on: socket)
        }
        do {
            try await open.wait(timeout: max(0, deadline - ProcessInfo.processInfo.systemUptime), timeoutError: noiseError("HiveMind WSS connect timed out."))
            try Task.checkCancellation()
            try lock.locked {
                guard self.socket === socket else { throw noiseError("Connection attempt was interrupted.") }
                connectedFlag = true
            }
            try await handshake.wait(timeout: max(0, deadline - ProcessInfo.processInfo.systemUptime), timeoutError: ThalovantTimeoutError("HiveMind WSS handshake timed out."))
            try Task.checkCancellation()
            try lock.locked {
                guard self.socket === socket, handshakeCompleteFlag else { throw noiseError("Connection closed during Noise negotiation.") }
            }
        } catch {
            // Only the task that created the attempt owns its teardown. A
            // joining caller's timeout/cancellation must not abort other users.
            if startsAttempt { handleSocketFailure(error, on: socket) }
            let verdict = await classify(error, socket: socket, attempt: attempt)
            // Only a KK handshake the hub refused is followed by XX. A close
            // after KK completed is a plain refusal: the hub could complete KK
            // only with the key it pinned, and XX would show it that key again.
            if let refusal = verdict as? ThalovantConnectionError, refusal.kind == .refused,
               attempt.pattern == "KKpsk0", !attempt.noiseCompleted {
                throw KKAttemptRefused(refusal: refusal)
            }
            throw verdict
        }
    }

    /// What a failed attempt means: a refusal and a changed hub key keep their
    /// kind; an upgrade answered 401 or 403 is a refusal; a close is one when
    /// its code is, during the handshake or within the settle window after it
    /// (waiting a moment for a code learnt late); anything else is what it was.
    ///
    /// A hub can close the link after the handshake completed and before this
    /// call returned -- it only has to read this side's HELLO first -- so a
    /// close is read whichever side of the handshake's end it fell on.
    func classify(_ error: Error, socket: any HiveSocket, attempt: LinkLifetime) async -> Error {
        if error is CancellationError { return error }
        if let verdict = error as? ThalovantConnectionError, verdict.kind != .other { return verdict }
        if let status = socket.upgradeStatus {
            if status == 401 || status == 403 {
                return ThalovantConnectionError("The hub refused this connection's credentials (HTTP \(status)).", kind: .refused)
            }
            return ThalovantConnectionError("The hub could not accept the WebSocket upgrade (HTTP \(status)).")
        }
        guard attempt.ended.isOpen else { return error }
        await attempt.awaitLateCode()
        let afterHandshake = attempt.handshakeTime != nil
        if attempt.refused {
            // Refused while this side's last handshake frames were going out
            // counts as right after it: the hub had read them.
            if afterHandshake || attempt.noiseCompleted { return attempt.refusalAfterHandshake() }
            let code = attempt.closeCode.map(String.init) ?? "no status"
            return ThalovantConnectionError(
                "The hub refused this connection's credentials: it closed the link during the handshake (\(code)).",
                kind: .refused)
        }
        return afterHandshake ? ThalovantConnectionError("The hub closed the link right after the handshake.") : error
    }

    public func disconnect() async {
        let (socket, session, open, handshake, ending) = lock.locked { () -> ((any HiveSocket)?, URLSession?, AsyncGate, AsyncGate, LinkLifetime?) in
            let pair = (self.socket, self.session, openGate, handshakeGate, currentLifetime)
            self.socket = nil; self.session = nil
            connectedFlag = false; handshakeCompleteFlag = false
            pinging?.cancel(); pinging = nil
            negotiator?.connection?.close(); negotiator = nil
            return pair
        }
        let error = noiseError("HiveMind WSS disconnected.")
        open.fail(error); handshake.fail(error)
        // Closed from this side: an end, not a refusal, unless the hub's own
        // close was on the socket already. Waiters are woken here, before the
        // cleanup.
        ending?.endHere(closeCode: socket?.peerCloseCode)
        socket?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
    }

    // MARK: Sending

    /// Sends one message and returns once it is written and the hub is known to
    /// hold the session, on the terms of `ThalovantClient.emit`.
    public func send(_ message: HiveMessage, encrypt: Bool = true) async throws {
        try await sendConfirmed(on: lifetime, hungUp: { $0.closedHere }) { onLink in
            try await write(message, encrypt: encrypt, onLink: onLink)
        }
    }

    /// Writes one message, and returns when it is written.
    private func write(
        _ message: HiveMessage, encrypt: Bool = true, onLink: (LinkLifetime) -> Void = { _ in }
    ) async throws {
        let (socket, connection, writer, link) = try lock.locked { () throws -> (any HiveSocket, NoiseConnection, NoiseSocketWriter, LinkLifetime?) in
            guard encrypt, let socket = self.socket, handshakeCompleteFlag, let connection = negotiator?.connection, connection.ready else {
                var failure = noiseError("HiveMind v3 messages require a completed Noise handshake and encryption.")
                failure.notSent = encrypt
                throw failure
            }
            return (socket, connection, self.writer, currentLifetime)
        }
        if let link { onLink(link) }
        #if DEBUG
        let barrier = lock.locked { () -> (@Sendable () async throws -> Void)? in
            let saved = applicationWriteBarrier; applicationWriteBarrier = nil; return saved
        }
        #endif
        // Here, not in its turn: there, a message that cannot be encoded would
        // count as a broken socket and end the link.
        let bytes: Data
        do { bytes = try JSONEncoder().encode(message) } catch {
            var failure = noiseError("The message cannot be encoded: \(safeTransportErrorMessage(error))")
            failure.unsendable = true
            throw failure
        }
        let place = SendPlace.current
        place?.wait()
        do {
            try await writer.send(place: place, frames: {
                try connection.encrypt(bytes).map { .data($0) }
            }, write: { frame in
                #if DEBUG
                try await barrier?()
                #endif
                try await socket.send(frame)
            }, onPhysicalFailure: { [weak self] error in
                // The callback remains owned by the physical task after its caller leaves.
                self?.handleWriteFailure(error, on: socket, link: link)
            })
        } catch is NoiseQueuedSendCancelled {
            throw CancellationError()
        } catch let late as QuestionTooLate {
            throw late.reason
        } catch is CancellationError {
            // Caller cancellation does not cancel an already admitted physical write.
            throw CancellationError()
        } catch {
            throw noiseError("HiveMind WSS send failed: \(safeTransportErrorMessage(error))")
        }
    }

    /// Sends one bus message, as `send(_:encrypt:)` does.
    public func emitBus(type: String, data: JSONObject, context: JSONObject) async throws {
        try await send(HiveWire.busMessage(type: type, data: data, context: context))
    }

    func emitBus(type: String, data: JSONObject, context: JSONObject, onLink: (LinkLifetime) -> Void) async throws {
        try await write(HiveWire.busMessage(type: type, data: data, context: context), onLink: onLink)
    }

    // MARK: Receiving

    private func startReceiveLoop(on socket: any HiveSocket) {
        let hearing = Hearing()
        Task { [weak self] in
            while true {
                guard let self else { return }
                do {
                    hearing.listens()
                    let frame = try await socket.receive()
                    hearing.reads()
                    guard self.lock.locked({ self.socket === socket }) else { return }
                    switch frame {
                    case .string(let text):
                        let (replies, connection, writer) = try self.lock.locked { () throws -> ([HiveMessage], NoiseConnection?, NoiseSocketWriter) in
                            guard self.socket === socket, !self.handshakeCompleteFlag, let negotiator = self.negotiator else {
                                throw noiseError("Unexpected cleartext frame after Noise negotiation.")
                            }
                            let replies = try negotiator.receive(HiveWire.decode(text: text, cryptoKey: nil))
                            // Noted as soon as it is chosen: a failed KK attempt
                            // is followed by an XX one.
                            if let pattern = negotiator.connection?.pattern { self.currentLifetime?.pattern = pattern }
                            if negotiator.connection?.ready == true { self.currentLifetime?.completeNoise() }
                            return (replies, negotiator.connection, self.writer)
                        }
                        for reply in replies {
                            try await writer.send(on: socket) { [.string(try HiveWire.encode(reply, cryptoKey: nil, encrypt: false))] }
                        }
                        if let connection, connection.ready {
                            let hello = HiveWire.helloMessage(siteId: self.identity.siteId, publicKey: self.identity.publicKey,
                                                            sessionId: "thalovant-swift-" + UUID().uuidString.lowercased())
                            try await writer.send(on: socket) { try connection.encrypt(JSONEncoder().encode(hello)).map { .data($0) } }
                            let link = self.lock.locked { () -> LinkLifetime? in
                                guard self.socket === socket else { return nil }
                                self.handshakeCompleteFlag = true
                                self.pinging = self.pings(socket, hearing)
                                self.currentLifetime?.completeHandshake()
                                self.handshakeGate.open()
                                return self.currentLifetime
                            }
                            if let link { self.watchSettleWindow(of: link, on: socket) }
                        }
                    case .data(let data):
                        let decoded = try self.lock.locked { () throws -> (Data, Bool)? in
                            guard self.socket === socket, self.handshakeCompleteFlag, let connection = self.negotiator?.connection else {
                                throw noiseError("Binary frame arrived before Noise negotiation completed.")
                            }
                            let decoded = try connection.decrypt(data)
                            // Any frame that decrypts -- JSON, WIRE-1 binary,
                            // one chunk of a larger message, the hub's own
                            // HELLO -- shows the hub accepted the credentials.
                            self.currentLifetime?.heardAuthenticatedFrame()
                            return decoded
                        }
                        if let (payload, isJSON) = decoded {
                            // The Noise framing marks each frame JSON or not.
                            // A frame marked binary is a WIRE-1 one -- how a hub
                            // answers speak:synth with the rendered audio, and
                            // how a file arrives. Refusing it here is what made
                            // every such frame unreachable.
                            let message = isJSON
                                ? try JSONDecoder().decode(HiveMessage.self, from: payload)
                                : try HiveWire.decodeBinaryFrame(payload)
                            try self.handleFrame(message, on: socket)
                        }
                    @unknown default:
                        throw noiseError("Unknown WebSocket frame type.")
                    }
                } catch {
                    // The close code is there when the hub closed the socket;
                    // a local failure leaves it invalid (0), which is no code.
                    self.handleSocketFailure(error, on: socket, closeCode: socket.peerCloseCode)
                    return
                }
            }
        }
    }

    /// Pings the hub when nothing was heard from it for a while, and ends the
    /// link, as a socket that broke does, when nothing comes back either.
    private func pings(_ socket: any HiveSocket, _ hearing: Hearing) -> Task<Void, Never> {
        let times = pingTimes
        return Task { [weak self] in
            do { try await hearing.waitForSilence(times, ping: socket.ping) } catch { return }
            self?.handleSocketFailure(
                ThalovantConnectionError("The hub did not answer a ping."), on: socket, closeCode: socket.peerCloseCode)
        }
    }

    /// How many looks past the settle window must find the link still open.
    private static let settleLooks = 3
    /// How long one look lasts, in seconds, and the most it may take and count:
    /// one that took longer ran in a program that was held up.
    private static let settleLook: TimeInterval = 0.005, settleLookLimit: TimeInterval = 0.25

    /// Decides that the hub kept `link`: it is still open once the settle
    /// window has passed and the reader has had its turn.
    ///
    /// The window running out does not say that by itself. When the program
    /// held every thread the reader could run on, or the whole process stood
    /// still, the timer and a close the hub sent long before are handled
    /// together, in any order. So after the window this looks a few more times:
    /// each look lets the socket hand over what it has and then sleeps, on the
    /// threads the reader runs on, and counts only if it was not itself held
    /// up. A close that was there in time ends the link in one of them.
    private func watchSettleWindow(of link: LinkLifetime, on socket: any HiveSocket) {
        guard link.undecided, let since = link.handshakeTime else { return }
        Task { [weak self] in
            func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
            let window = TimeInterval(LinkLifetime.refusalSettleMs) / 1000
            try? await link.judged.wait(timeout: max(0, since + window - now()), timeoutError: nil)
            var looks = Self.settleLooks
            while link.undecided {
                if let code = socket.peerCloseCode {
                    // The socket has the hub's close and the reader does not
                    // yet. It ends the link; this does if it never comes.
                    try? await link.ended.wait(timeout: 5, timeoutError: nil)
                    self?.handleSocketClosed(ThalovantConnectionError("HiveMind WSS closed (\(code))."), closeCode: code, on: socket)
                    return
                }
                guard looks > 0 else { return link.hold() }
                let began = now()
                await socket.handOver()
                try? await Task.sleep(nanoseconds: UInt64(Self.settleLook * 1_000_000_000))
                looks = now() - began <= Self.settleLookLimit ? looks - 1 : Self.settleLooks
            }
        }
    }

    /// A write that failed while the hub's verdict was out: its close may be
    /// what broke the link, and the reader may be about to read it. The reader
    /// gets the time a late close code has before the link is ended without one.
    private func handleWriteFailure(_ error: Error, on socket: any HiveSocket, link: LinkLifetime?) {
        guard let link, link.undecided, socket.peerCloseCode == nil else {
            handleSocketFailure(error, on: socket, closeCode: socket.peerCloseCode)
            return
        }
        Task { [weak self] in
            try? await link.ended.wait(timeout: TimeInterval(LinkLifetime.closeCodeGraceMs) / 1000, timeoutError: nil)
            self?.handleSocketFailure(error, on: socket, closeCode: socket.peerCloseCode)
        }
    }

    func handleSocketOpen(on socket: any HiveSocket) {
        lock.locked { if self.socket === socket { openGate.open() } }
    }

    func handleSocketClosed(_ error: ThalovantConnectionError, closeCode: Int? = nil, on socket: any HiveSocket) {
        let late = lock.locked { () -> LinkLifetime? in
            guard self.socket !== socket, retiredSocket === socket else { return nil }
            return retiredLifetime
        }
        if let late {
            late.end(closeCode: closeCode)
            return
        }
        handleSocketFailure(error, on: socket, closeCode: closeCode)
    }

    private func handleSocketFailure(_ error: Error, on socket: any HiveSocket, closeCode: Int? = nil) {
        let detail = safeTransportErrorMessage(error)
        let explanation = detail.contains("WebSockets not supported by libcurl")
            ? "This Linux FoundationNetworking/libcurl build has no WebSocket support. Use a Swift distribution compiled with WebSocket support; Noise negotiation has not started."
            : "HiveMind WSS connection failed: \(detail)"
        // A refusal or a changed hub key keeps its kind through the gates.
        let failure = ThalovantConnectionError(explanation, kind: (error as? ThalovantConnectionError)?.kind ?? .other)
        let detached = lock.locked { () -> (URLSession?, AsyncGate, AsyncGate)? in
            guard self.socket === socket else { return nil }
            let ending = currentLifetime
            let old = (session, openGate, handshakeGate)
            self.socket = nil; session = nil; connectedFlag = false; handshakeCompleteFlag = false
            pinging?.cancel(); pinging = nil
            lastErrorMessage = failure.message
            negotiator?.connection?.close(); negotiator = nil
            retiredSocket = socket; retiredLifetime = ending
            // With the socket, not after it: a disconnect() in between would
            // end the link without the hub's code.
            ending?.end(closeCode: closeCode)
            return old
        }
        guard let (session, open, handshake) = detached else { return }
        open.fail(failure); handshake.fail(failure)
        socket.cancel(with: .goingAway, reason: nil); session?.invalidateAndCancel()
    }

    func handleFrame(_ message: HiveMessage, on socket: any HiveSocket) throws {
        // Admit callbacks for the same socket that supplied the decrypted frame.
        // There is no async hop between admission and delivery. Handlers run
        // outside the lock so application callbacks can register/remove handlers.
        let snapshot = try lock.locked { () throws -> ([(JSONObject) -> Void], [(HiveMessage) -> Void])? in
            guard self.socket === socket, handshakeCompleteFlag else { return nil }
            guard message.msgType != "handshake", message.msgType != "shake" else {
                throw noiseError("Unexpected handshake inside an established Noise session.")
            }
            let bus = message.msgType == "bus" ? Array(busHandlers.values) : []
            return (bus, Array(messageHandlers.values))
        }
        guard let (bus, messages) = snapshot else { return }
        for handler in bus { handler(message.payload) }
        for handler in messages { handler(message) }
    }

}

/// Serialize encryption and socket sends together. Actor reentrancy does not
/// reorder nonce assignment: each task waits for its predecessor before sealing.
// A queued cancellation has not consumed a nonce or touched the socket.
struct NoiseQueuedSendCancelled: Error {}

/// A question's time ended while it waited for the writer.
private struct SendPlaceExpired: Error {}

private final class NoiseWriteState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false, started = false, finished = false
    private var storedFailure: Error?
    func begin() -> Bool {
        lock.locked { if cancelled { return false }; started = true; return true }
    }
    func cancel() { lock.locked { cancelled = true } }
    var hasStarted: Bool { lock.locked { started } }
    func finish(_ error: Error? = nil) -> Bool {
        lock.locked {
            guard !finished else { return false }
            finished = true; storedFailure = error; return true
        }
    }
    var failure: Error? { lock.locked { storedFailure } }
}

actor NoiseSocketWriter {
    private var tail: Task<Void, Error>?
    private let physicalWriteTimeout: TimeInterval
    init(physicalWriteTimeout: TimeInterval = 20) {
        precondition(physicalWriteTimeout.isFinite && physicalWriteTimeout > 0 && physicalWriteTimeout <= Double(Int32.max) / 1000)
        self.physicalWriteTimeout = physicalWriteTimeout
    }
    #if DEBUG
    private(set) var queuedEntryCount = 0
    #endif
    func send(on socket: any HiveSocket,
              frames: @escaping @Sendable () throws -> [URLSessionWebSocketTask.Message]) async throws {
        try await send(frames: frames, write: { try await socket.send($0) })
    }
    /// A question gives its `place` in line: its turn ends with its time, and
    /// one given up in line is skipped.
    func send(place: SendPlace? = nil,
              frames: @escaping @Sendable () throws -> [URLSessionWebSocketTask.Message],
              write: @escaping @Sendable (URLSessionWebSocketTask.Message) async throws -> Void,
              onPhysicalFailure: @escaping @Sendable (Error) -> Void = { _ in }) async throws {
        let previous = tail
        let completion = AsyncGate(), state = NoiseWriteState()
        #if DEBUG
        queuedEntryCount += 1
        #endif
        let next = Task {
            defer {
                #if DEBUG
                queuedEntryCount -= 1
                #endif
            }
            do {
                if let previous { try await previous.value }
                // A skipped queued entry succeeds for its successor without consuming a nonce.
                guard state.begin() else { completion.fail(NoiseQueuedSendCancelled()); return }
                do { try place?.admit() } catch { completion.fail(error); return }
                // Admission transfers ownership to this task; caller cancellation cannot cancel it.
                let physical = Task {
                    for message in try frames() {
                        try Task.checkCancellation()
                        try await write(message)
                    }
                }
                let expiry = Task {
                    do { try await Task.sleep(nanoseconds: UInt64(physicalWriteTimeout * 1_000_000_000)) }
                    catch { return }
                    let error = ThalovantTimeoutError("HiveMind physical write timed out.")
                    if state.finish(error) {
                        onPhysicalFailure(error); completion.fail(error); physical.cancel()
                    }
                }
                defer { expiry.cancel() }
                do {
                    try await physical.value
                    if state.finish() { completion.open() }
                    if let failure = state.failure { throw failure }
                } catch {
                    if state.finish(error) { onPhysicalFailure(error); completion.fail(error) }
                    throw state.failure ?? error
                }
            } catch {
                completion.fail(error)
                throw error
            }
        }
        // The tail remains pending through actual physical cleanup, even after timeout/cancellation.
        tail = next
        do {
            try await withTaskCancellationHandler(operation: {
                if let place {
                    do { return try await completion.wait(timeout: place.left, timeoutError: SendPlaceExpired()) }
                    catch is SendPlaceExpired where place.withdraw() { throw place.late() }
                    catch is SendPlaceExpired { /* Being written: the write has its own limit. */ }
                }
                try await completion.wait(timeout: nil, timeoutError: nil)
            }, onCancel: { state.cancel() })
        } catch is CancellationError where Task.isCancelled && !state.hasStarted {
            throw NoiseQueuedSendCancelled()
        }
    }
}

/// URLSession delegate translating socket open/close callbacks into transport state.
final class WebSocketOpenDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private weak var transport: HiveMindWSSTransport?
    /// The socket this session carries; set once it exists.
    weak var socket: URLSessionHiveSocket?

    init(transport: HiveMindWSSTransport) {
        self.transport = transport
    }

    /// No redirect is followed. A hub never answers with one, the access key
    /// is in the address, and the next address could be a plain `http://` one.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard let socket, socket.task === webSocketTask else { return }
        transport?.handleSocketOpen(on: socket)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        guard let socket, socket.task === webSocketTask else { return }
        let suffix = reason.flatMap { String(data: $0, encoding: .utf8) }.map { ": \($0)" } ?? ""
        transport?.handleSocketClosed(
            ThalovantConnectionError("HiveMind WSS closed (\(closeCode.rawValue))\(suffix)."),
            closeCode: closeCode.rawValue, on: socket
        )
    }
}
