import Foundation

/// Local connection status. Endpoints and credentials are deliberately absent.
public struct ThalovantConnectionInfo: Equatable, Sendable {
    public let phase: String
    public let lastError: String?
    public init(phase: String = "idle", lastError: String? = nil) { self.phase = phase; self.lastError = lastError }
}

public struct ThalovantHealth: Equatable, Sendable {
    public let connected: Bool
    /// Whether this side has finished the handshake. After XX that is before
    /// the hub has judged this client's key; `confirmed` is the hub's side.
    public let handshakeComplete: Bool
    public let transportAlive: Bool
    /// Whether the link is up and the hub is known to hold the session: the
    /// handshake was KK, the hub has sent a frame under the session's keys, or
    /// the link was still open 750 ms after the handshake.
    public let confirmed: Bool
    public let connection: ThalovantConnectionInfo
    public var ok: Bool { connected && handshakeComplete && transportAlive && confirmed && connection.lastError == nil }
}

public struct ThalovantDoctorCheck: Equatable, Sendable {
    public let name: String
    public let ok: Bool
    public let detail: String
}
public struct ThalovantDoctorReport: Equatable, Sendable {
    public let checks: [ThalovantDoctorCheck]
    public var ok: Bool { checks.allSatisfy { $0.ok } }
}

extension ThalovantClient {
    /// The link as this side sees it now, without waiting. The phase `ready`
    /// says this side finished the handshake; right after a first connection
    /// the hub may still refuse it. `healthcheck` waits for the hub's side.
    public func connectionInfo() -> ThalovantConnectionInfo { transport.connectionInfo }
    public func connectWithInfo(timeout: TimeInterval = 6) async throws -> ThalovantConnectionInfo {
        try await connect(timeout: timeout)
        return connectionInfo()
    }
    /// Connects if needed and returns the health of a link the hub holds; it
    /// does not assert health of every hub skill.
    ///
    /// `connect()` returns when this side has finished the handshake; after XX
    /// that is before the hub has judged it (see `emit`). So on a link just
    /// opened with XX this waits, beyond `timeout`, for the hub to send a
    /// frame, keep the link for 750 ms, or close it. Any other link adds no
    /// wait.
    ///
    /// Throws `ThalovantConnectionError` of kind `.refused` when the hub
    /// refused the link: that is no state to poll again. A link that dropped
    /// any other way is a snapshot that is not `ok`, and so is one that looks up
    /// while the hub's verdict could not be had (`confirmed` false).
    public func healthcheck(timeout: TimeInterval = 6) async throws -> ThalovantHealth {
        try await connect(timeout: timeout)
        let link = transport.lifetime
        if let refusal = try await link?.awaitVerdict() { throw refusal }
        // The snapshot first and the verdict after, all of one connection: one
        // that ended or was replaced meanwhile can only make this say less.
        let up = transport.connected, complete = transport.handshakeComplete
        var connection = connectionInfo()
        let confirmed = up && complete && transport.lifetime === link
            && link.map { $0.held && !$0.ended.isOpen } ?? true
        if up, complete, !confirmed, connection.lastError == nil {
            connection = ThalovantConnectionInfo(
                phase: "handshake", lastError: "The hub has not confirmed this session.")
        }
        return ThalovantHealth(connected: up, handshakeComplete: complete, transportAlive: up,
            confirmed: confirmed, connection: connection)
    }
    /// Checks the identity, the endpoint and the link, as `healthcheck` does. A
    /// link the hub refused, or a `ws://` hub the SDK will not dial, is a failed
    /// `connect` check with the refusal as its detail.
    public func doctor(timeout: TimeInterval = 6) async throws -> ThalovantDoctorReport {
        var checks = [ThalovantDoctorCheck(name: "identity", ok: true, detail: "Client identity loaded."),
            ThalovantDoctorCheck(name: "endpoint", ok: identity.endpointFor(.wss) != nil, detail: "WSS endpoint availability.")]
        do {
            let health = try await healthcheck(timeout: timeout)
            checks.append(ThalovantDoctorCheck(name: "connect", ok: health.ok, detail: "Authenticated WSS transport state."))
        } catch is CancellationError { throw CancellationError() }
          catch let refusal as ThalovantConnectionError where refusal.kind == .refused || refusal.cleartextRefused {
            checks.append(ThalovantDoctorCheck(name: "connect", ok: false, detail: refusal.message))
        } catch { checks.append(ThalovantDoctorCheck(name: "connect", ok: false, detail: "Authenticated WSS connection failed.")) }
        return ThalovantDoctorReport(checks: checks)
    }

    /// Wait for one event; cancellation, timeout and transport loss remove the subscription.
    public func waitForEvent(_ eventName: String, timeout: TimeInterval = 12,
        sessionId: String? = nil, requestId: String? = nil,
        predicate: @escaping @Sendable (ThalovantEvent) -> Bool = { _ in true }
    ) async throws -> ThalovantEvent {
        try validateRuntimeTimeout(timeout)
        let started = ProcessInfo.processInfo.systemUptime
        let state = RuntimeEventState()
        let subscription = on(eventName, sessionId: sessionId, requestId: requestId) { event in
            if predicate(event) { state.keep(event) }
        }
        defer { subscription.close() }
        try await connect(timeout: timeout)
        try await waitRuntime(state.gate, timeout: max(0, timeout - (ProcessInfo.processInfo.systemUptime - started)))
        guard let event = state.value else { throw ThalovantTimeoutError("Hub did not emit the requested event.") }
        return event
    }

    /// A bounded asynchronous event stream. Overflow fails explicitly instead of dropping events silently.
    public func listen(_ eventName: String, timeout: TimeInterval? = nil, maxEvents: Int? = nil,
        sessionId: String? = nil, requestId: String? = nil,
        predicate: @escaping @Sendable (ThalovantEvent) -> Bool = { _ in true }
    ) -> AsyncThrowingStream<ThalovantEvent, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            if let timeout, !timeout.isFinite || timeout <= 0 {
                continuation.finish(throwing: ThalovantRuntimeError("timeout must be finite and positive.")); return
            }
            if let maxEvents, maxEvents < 0 {
                continuation.finish(throwing: ThalovantRuntimeError("maxEvents must be non-negative.")); return
            }
            if maxEvents == 0 { continuation.finish(); return }
            let counter = RuntimeStreamCounter()
            let subscription = on(eventName, sessionId: sessionId, requestId: requestId) { event in
                guard predicate(event) else { return }
                switch continuation.yield(event) {
                case .dropped: continuation.finish(throwing: ThalovantRuntimeError("Event stream buffer overflow."))
                case .enqueued:
                    if let maxEvents, counter.increment() >= maxEvents { continuation.finish() }
                case .terminated: break
                @unknown default: break
                }
            }
            let monitor = Task {
                let deadline = timeout.map { ProcessInfo.processInfo.systemUptime + $0 }
                do {
                    try await connect(timeout: min(timeout ?? 6, 6))
                    while !Task.isCancelled {
                        if let deadline, ProcessInfo.processInfo.systemUptime >= deadline { continuation.finish(); return }
                        try requireRuntimeConnected()
                        try await Task.sleep(nanoseconds: 50_000_000)
                    }
                } catch is CancellationError { continuation.finish() }
                  catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { @Sendable _ in subscription.close(); monitor.cancel() }
        }
    }

    /// Sends a structured action without waiting for a reply. Returns on the
    /// terms of `emit`.
    public func sendAction(_ payload: String, title: String? = nil, lang: String = "en-us",
        context: JSONObject = [:], sessionId: String? = nil, requestId: String? = nil
    ) async throws {
        let prompt = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw ThalovantRuntimeError("sendAction() requires a non-empty payload.") }
        let input: JSONObject = ["kind": .string("action"), "title": title.map(JSONValue.string) ?? .null, "payload": .string(prompt)]
        try await sendUtterance(prompt, lang: lang, context: mergeRuntimeContext(context, ["input": .object(input)]),
            sessionId: sessionId, requestId: requestId)
    }

    /// Exact text and structured metadata are carried in both event data and context.
    /// Returns on the terms of `emit`.
    public func sendCode(_ value: String, kind: String = "code", label: String? = nil, lang: String = "en-us",
        context: JSONObject = [:], sessionId: String? = nil, requestId: String? = nil
    ) async throws {
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw ThalovantRuntimeError("sendCode() requires a non-empty value.") }
        let input: JSONObject = ["kind": .string(kind), "label": label.map(JSONValue.string) ?? .null,
            "value": .string(code), "exact": .bool(true)]
        var data = utterancePayload(text: code, lang: lang); data["input"] = .object(input)
        let correlated = contextWithCorrelation(mergeRuntimeContext(context, ["input": .object(input)]),
            sessionId: sessionId ?? newSessionId(), siteId: identity.siteId, lang: lang, requestId: requestId ?? newRequestId())
        try await emit(ThalovantEvents.recognizerLoopUtterance, data: data, context: correlated)
    }

    /// Direct query/cascade exchange, strictly scoped by query id. Never automatically replayed.
    ///
    /// A query the hub completes (`hive.query.complete`) with no speech and no
    /// failure throws `ThalovantTimeoutError` of kind `.noReply`. One it never
    /// completes is never `.noReply`: `hive.policy.denied` or
    /// `hive.query.timeout` still ends it with the speech or that failure, and
    /// otherwise the deadline throws a `ThalovantTimeoutError` of kind `.other`.
    public func query(_ text: String, timeout: TimeInterval = 12, lang: String = "en-us", context: JSONObject = [:],
        sessionId: String? = nil, requestId: String? = nil, queryId: String? = nil
    ) async throws -> ThalovantReply {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw ThalovantRuntimeError("query() requires a non-empty prompt.") }
        try validateRuntimeTimeout(timeout)
        guard transport.supportsHiveMessages else { throw ThalovantRuntimeError("This transport does not support HiveMind query frames.") }
        try Task.checkCancellation()
        let started = ProcessInfo.processInfo.systemUptime
        @Sendable func remaining() -> TimeInterval { max(0, timeout - (ProcessInfo.processInfo.systemUptime - started)) }
        let request = requestId ?? newRequestId(), session = sessionId ?? newSessionId(), query = queryId ?? request
        let correlation = try reserveRuntimeID(query, query: true)
        defer { correlation.close() }
        let state = RuntimeQueryState()
        let token = transport.addMessageHandler { message in
            guard ["query", "cascade"].contains(message.msgType),
                  (message.metadata["query_id"]?.stringValue ?? message.metadata["queryId"]?.stringValue) == query,
                  let event = runtimeQueryEvent(message.payload) else { return }
            state.accept(event)
        }
        defer { transport.removeMessageHandler(token) }
        let operation = Task {
            do {
                try Task.checkCancellation()
                let connectBudget = remaining()
                guard connectBudget > 0 else { throw ThalovantTimeoutError("Query budget expired before connecting.") }
                try await self.connect(timeout: connectBudget)
                try Task.checkCancellation()
                state.ready()
                let correlated = contextWithCorrelation(context, sessionId: session, siteId: self.identity.siteId, lang: lang, requestId: request)
                let bus = HiveMessage(msgType: "bus", payload: ["type": .string(ThalovantEvents.recognizerLoopUtterance),
                    "data": .object(utterancePayload(text: prompt, lang: lang)), "context": .object(correlated)])
                try await self.transport.sendHiveFrame(HiveMessage(msgType: "query", payload: encodedJSONObject(bus), metadata: ["query_id": .string(query)]))
            } catch { state.failOperation(error) }
        }
        defer { operation.cancel() }
        try await state.progressGate.wait(timeout: remaining(), timeoutError: ThalovantTimeoutError("Hub did not complete the query in time."))
        try await waitRuntime(state.gate, timeout: remaining())
        try Task.checkCancellation()
        return try state.reply(sessionId: session, requestId: request)
    }

    public func conversation(sessionId: String = newSessionId(), lang: String = "en-us", context: JSONObject = [:]) -> ThalovantConversation {
        ThalovantConversation(client: self, sessionId: sessionId, lang: lang, context: context)
    }

    private func requireRuntimeConnected() throws {
        guard transport.connected && transport.handshakeComplete else {
            throw ThalovantConnectionError("HiveMind transport disconnected while waiting.")
        }
    }
    private func waitRuntime(_ gate: AsyncGate, timeout: TimeInterval) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await gate.wait(timeout: timeout, timeoutError: ThalovantTimeoutError("Hub did not complete the request in time.")) }
            group.addTask {
                while true { try await Task.sleep(nanoseconds: 100_000_000); try self.requireRuntimeConnected() }
            }
            _ = try await group.next()
        }
    }
}

func validateRuntimeTimeout(_ timeout: TimeInterval) throws {
    guard timeout.isFinite, timeout > 0, timeout <= Double(Int32.max) / 1000 else { throw ThalovantRuntimeError("timeout must be finite and positive.") }
}
private func runtimeQueryEvent(_ raw: JSONObject) -> ThalovantEvent? {
    var payload = raw
    for _ in 0..<16 {
        if let event = ThalovantEvent.fromBusPayload(payload) { return event }
        guard let inner = payload["payload"]?.objectValue else { return nil }
        payload = inner
    }
    return nil
}
private final class RuntimeEventState: @unchecked Sendable {
    let gate = AsyncGate(); private let lock = NSLock(); private var stored: ThalovantEvent?
    var value: ThalovantEvent? { lock.locked { stored } }
    func keep(_ event: ThalovantEvent) { lock.locked { if stored == nil { stored = event; gate.open() } } }
}
private final class RuntimeStreamCounter: @unchecked Sendable {
    private let lock = NSLock(); private var value = 0
    func increment() -> Int { lock.locked { value += 1; return value } }
}
private final class RuntimeQueryState: @unchecked Sendable {
    let progressGate = AsyncGate()
    let gate = AsyncGate(); private let lock = NSLock()
    private var events: [ThalovantEvent] = [], fragments: [String] = []
    private var mediaBudget = ReplyMediaBudget()
    private var failure: ThalovantEvent?, complete = false
    private var hubFinished = false
    private var responseSessionId: String?
    func ready() { progressGate.open() }
    func failOperation(_ error: Error) {
        lock.locked {
            guard !complete else { return }
            complete = true; gate.fail(error); progressGate.open()
        }
    }
    func accept(_ event: ThalovantEvent) {
        lock.locked {
            guard !complete && mediaBudget.accept(event) else { return }; events.append(event)
            if responseSessionId == nil, let session = event.sessionId, !session.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { responseSessionId = session }
            if event.name == "hive.query.complete" { complete = true; hubFinished = true; gate.open(); progressGate.open() }
            else if [ThalovantEvents.speak, ThalovantEvents.ovosUtteranceSpeak].contains(event.name) {
                let fragment = event.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                if !fragment.isEmpty && fragments.last != fragment { fragments.append(fragment) }
            } else if [ThalovantEvents.policyDenied, ThalovantEvents.queryTimeout].contains(event.name) {
                failure = event; complete = true; gate.open(); progressGate.open()
            } else if event.isFailure { failure = event }
        }
    }
    func reply(sessionId: String, requestId: String) throws -> ThalovantReply {
        try lock.locked {
            if fragments.isEmpty {
                if let failure { throw ThalovantRuntimeError("Hub reported \(failure.name).") }
                // Only `hive.query.complete` says the hub finished.
                guard hubFinished else { throw ThalovantTimeoutError("Hub did not complete the query in time.") }
                throw ThalovantTimeoutError("Hub completed the query without a speak reply.", kind: .noReply)
            }
            let terminalFailure = failure.flatMap { [ThalovantEvents.policyDenied, ThalovantEvents.queryTimeout].contains($0.name) ? $0 : nil }
            return ThalovantReply(text: fragments.joined(separator: " "), displayText: stripSsml(fragments.joined(separator: " ")), utterances: fragments, handled: terminalFailure == nil, ok: terminalFailure == nil,
                sessionId: responseSessionId ?? sessionId, requestId: requestId, events: events, failureEvent: terminalFailure, droppedMedia: mediaBudget.dropped)
        }
    }
}

func mergeRuntimeContext(_ base: JSONObject, _ extra: JSONObject) -> JSONObject {
    var result = base
    for (key, value) in extra {
        if let left = result[key]?.objectValue, let right = value.objectValue { result[key] = .object(mergeRuntimeContext(left, right)) }
        else { result[key] = value }
    }
    return result
}

/// Stable session wrapper sharing the client's connection.
public final class ThalovantConversation: Sendable {
    public let client: ThalovantClient, sessionId: String, lang: String, context: JSONObject
    init(client: ThalovantClient, sessionId: String, lang: String, context: JSONObject) {
        self.client = client; self.sessionId = sessionId; self.lang = lang; self.context = context
    }
    public func ask(_ text: String, timeout: TimeInterval? = nil, context: JSONObject = [:]) async throws -> ThalovantReply {
        try await client.ask(text, timeout: timeout, lang: lang, context: mergeRuntimeContext(self.context, context), sessionId: sessionId)
    }
    public func query(_ text: String, timeout: TimeInterval = 12, context: JSONObject = [:]) async throws -> ThalovantReply {
        try await client.query(text, timeout: timeout, lang: lang, context: mergeRuntimeContext(self.context, context), sessionId: sessionId)
    }
    public func sendUtterance(_ text: String, context: JSONObject = [:]) async throws {
        try await client.sendUtterance(text, lang: lang, context: mergeRuntimeContext(self.context, context), sessionId: sessionId)
    }
    public func sendAction(_ payload: String, title: String? = nil, context: JSONObject = [:]) async throws {
        try await client.sendAction(payload, title: title, lang: lang, context: mergeRuntimeContext(self.context, context), sessionId: sessionId)
    }
    public func sendCode(_ value: String, kind: String = "code", label: String? = nil, context: JSONObject = [:]) async throws {
        try await client.sendCode(value, kind: kind, label: label, lang: lang, context: mergeRuntimeContext(self.context, context), sessionId: sessionId)
    }
    public func on(_ eventName: String, handler: @escaping (ThalovantEvent) -> Void) -> ThalovantSubscription {
        client.on(eventName, sessionId: sessionId, handler: handler)
    }
    public func waitForEvent(_ eventName: String, timeout: TimeInterval = 12,
        predicate: @escaping @Sendable (ThalovantEvent) -> Bool = { _ in true }) async throws -> ThalovantEvent {
        try await client.waitForEvent(eventName, timeout: timeout, sessionId: sessionId, predicate: predicate)
    }
    public func listen(_ eventName: String, timeout: TimeInterval? = nil, maxEvents: Int? = nil) -> AsyncThrowingStream<ThalovantEvent, Error> {
        client.listen(eventName, timeout: timeout, maxEvents: maxEvents, sessionId: sessionId)
    }
    public func emit(_ eventType: String, data: JSONObject = [:], context: JSONObject = [:]) async throws {
        try await client.emit(eventType, data: data, context: contextWithCorrelation(mergeRuntimeContext(self.context, context),
            sessionId: sessionId, siteId: client.identity.siteId, lang: lang))
    }
}
