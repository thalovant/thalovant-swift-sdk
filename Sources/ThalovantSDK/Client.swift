import Foundation

/// Handle for a registered event handler; `close()` removes it.
public final class ThalovantSubscription: @unchecked Sendable {
    private let closeFn: () -> Void
    private let lock = NSLock()
    private var closed = false

    init(_ closeFn: @escaping () -> Void) {
        self.closeFn = closeFn
    }

    public func close() {
        lock.lock()
        let alreadyClosed = closed
        closed = true
        lock.unlock()
        if !alreadyClosed {
            closeFn()
        }
    }

    public func unsubscribe() {
        close()
    }
}

/// Data-plane client for a Thalovant hub. Speaks v3 Noise over WSS;
/// requesting the HTTPS or MQTT transport throws
/// `ThalovantUnsupportedProtocolError`.
public final class ThalovantClient: @unchecked Sendable {
    public let identity: ThalovantIdentity
    let transport: any HiveMindBusTransport
    private let replySettle: TimeInterval
    private let emptyReplyWait: TimeInterval
    // Internal so a test can hold it and see what waits for it.
    let correlationLock = NSLock()
    private var activeAskIDs = Set<String>()
    private var activeQueryIDs = Set<String>()
    /// When each fire-and-forget utterance went out; see `utterancesInFlight()`.
    private var untrackedSends: [Date] = []
    private let linkLock = NSLock()
    /// Whether this client has had a link since a question last waited for one
    /// in vain: only then does a question wait for the link.
    private let linkProof = LinkProof()
    /// Counts the times this client's link was closed from here, so a waiting
    /// question sees the one that ends it.
    private var closes = 0

    /// The conversation each session id is in the middle of.
    ///
    /// A hub keeps nothing for a named session, so what the last turn activated
    /// comes back on `ovos.utterance.handled` and has to be sent again with the
    /// next utterance or it is gone. Bounded, because a long-lived client
    /// handed a fresh session id per turn must not accumulate one entry per
    /// turn for ever; a satellite runs one session for its whole life.
    /// One conversation, however many session ids reach it.
    ///
    /// Filed as an entry per id they aged and were evicted separately, so a
    /// caller continuing under the id it sent could lose the carry while one
    /// using the hub's answering id kept it -- and the cap counted names
    /// rather than conversations.
    final class ConversationEntry {
        let group: [String]
        let kept: [String: JSONValue]
        var sequence: UInt64
        init(group: [String], kept: [String: JSONValue], sequence: UInt64) {
            self.group = group; self.kept = kept; self.sequence = sequence
        }
    }

    var conversations: [String: ConversationEntry] = [:]
    private var conversationSequence: UInt64 = 0
    private static let maxRememberedConversations = 32

    /// Session ids one conversation answers to. The cap above counts a group
    /// once, so without this a hub that re-translates the id every turn could
    /// grow a single group without limit.
    private static let maxConversationAliases = 8

    /// Keep the session a hub returned, to send with the next utterance.
    func rememberConversation(_ sessionIds: [String], session: [String: JSONValue]?) {
        var kept: [String: JSONValue] = [:]
        for field in conversationSessionFields {
            guard let value = session?[field] else { continue }
            switch value {
            case .null: continue
            case .array(let items) where items.isEmpty: continue
            case .object(let fields) where fields.isEmpty: continue
            // An empty scalar is not carried state: keeping `response_mode: ""`
            // spent one of the entries the cap allows on a cleared session, so
            // eviction could drop a session that still had state.
            case .string(let text) where text.isEmpty: continue
            default: kept[field] = value
            }
        }
        var keys: [String] = []
        for id in sessionIds where !keys.contains(id) { keys.append(id) }
        guard !keys.isEmpty else { return }

        correlationLock.lock()
        defer { correlationLock.unlock() }
        // Take over every id these already reach rather than dropping them: a
        // turn continued under the hub's id must not forget the id a satellite
        // still uses for the same conversation.
        var index = 0
        while index < keys.count {
            if let previous = conversations.removeValue(forKey: keys[index]) {
                for sibling in previous.group {
                    conversations.removeValue(forKey: sibling)
                    if !keys.contains(sibling) { keys.append(sibling) }
                }
            }
            index += 1
        }
        // Forgetting is the state, not the absence of one: a turn that ended
        // with nothing active must not leave the old entry to resurrect it.
        guard !kept.isEmpty else {
            for key in keys { conversations.removeValue(forKey: key) }
            return
        }
        // This turn's ids come first and inherited ones after, so the tail is
        // the stalest and the id the next turn sends is kept.
        if keys.count > Self.maxConversationAliases { keys.removeLast(keys.count - Self.maxConversationAliases) }
        conversationSequence += 1
        let entry = ConversationEntry(group: keys, kept: kept, sequence: conversationSequence)
        for key in keys { conversations[key] = entry }
        // Evict whole conversations, oldest first. `conversations.keys.first`
        // is whatever the hash happens to yield, not the oldest entry, so it
        // could drop the alias just stored.
        while Set(conversations.values.map(\.sequence)).count > Self.maxRememberedConversations {
            guard let oldest = conversations.values.min(by: { $0.sequence < $1.sequence }) else { break }
            for sibling in oldest.group { conversations.removeValue(forKey: sibling) }
        }
    }

    /// Put the last turn's conversation state back into this turn.
    func continueConversation(_ context: [String: JSONValue], sessionId: String) -> [String: JSONValue] {
        correlationLock.lock()
        let entry = conversations[sessionId]
        // Most recently used: a client juggling more conversations than the cap
        // keeps the ones it is actually using.
        if let entry {
            conversationSequence += 1
            entry.sequence = conversationSequence
        }
        correlationLock.unlock()
        guard let previous = entry?.kept else { return context }
        var next = context
        var session: [String: JSONValue] = [:]
        if case .object(let existing)? = context["session"] { session = existing }
        next["session"] = .object(carryConversation(previous: previous, session: session))
        return next
    }

    /// How many utterances this client may still have refused, for a denial
    /// with no request id: asks and queries while they wait, and a
    /// fire-and-forget utterance for the shared grace window after it went out.
    func utterancesInFlight() -> (asks: Int, queries: Int, sends: Int) {
        correlationLock.locked {
            pruneUntrackedSends()
            return (activeAskIDs.count, activeQueryIDs.count, untrackedSends.count)
        }
    }

    /// Notes a fire-and-forget utterance, pruning as it goes: a client that only
    /// ever sends and never asks would otherwise keep one entry per send for as
    /// long as it lives.
    private func recordUntrackedSend() -> Date {
        correlationLock.locked {
            let sent = Date()
            untrackedSends.append(sent)
            pruneUntrackedSends()
            return sent
        }
    }

    /// Takes one record back: its message cannot be encoded, so none of it went out.
    private func forgetUntrackedSend(_ sent: Date) {
        correlationLock.locked {
            if let index = untrackedSends.firstIndex(of: sent) { untrackedSends.remove(at: index) }
        }
    }

    /// Drops what is past the grace window, and any excess beyond the cap.
    /// The caller holds `correlationLock`.
    private func pruneUntrackedSends() {
        let cutoff = Date().addingTimeInterval(-Refusal.untrackedUtteranceGrace)
        untrackedSends.removeAll { $0 <= cutoff }
        if untrackedSends.count > 1024 { untrackedSends.removeFirst(untrackedSends.count - 1024) }
    }

    func reserveRuntimeID(_ id: String, query: Bool) throws -> ThalovantSubscription {
        try correlationLock.locked {
            let inserted = query ? activeQueryIDs.insert(id).inserted : activeAskIDs.insert(id).inserted
            guard inserted else { throw ThalovantRuntimeError("The correlation ID is already active for this operation type on this client.") }
        }
        return ThalovantSubscription {
            self.correlationLock.locked {
                if query { self.activeQueryIDs.remove(id) } else { self.activeAskIDs.remove(id) }
            }
        }
    }

    /// A client for `identity` over its WSS endpoint; it does not dial until
    /// `connect()` or a call that needs the link.
    ///
    /// `allowCleartext` lets it dial a `ws://` hub that is not on this
    /// machine. Without it such a hub is never dialed: the connect throws a
    /// `ThalovantConnectionError` with `cleartextRefused` set, because the
    /// access key travels in the URL. `wss://`, and `ws://` to `localhost`,
    /// 127.0.0.0/8 or `::1`, never need it.
    public init(
        identity: ThalovantIdentity,
        hubProtocol: HubProtocol = .wss,
        userAgent: String = defaultThalovantUserAgent,
        replySettle: TimeInterval = 0.25,
        emptyReplyWait: TimeInterval = 5,
        noiseStore: (any ThalovantNoiseStore)? = nil,
        allowCleartext: Bool = false
    ) throws {
        switch hubProtocol {
        case .wss:
            break
        case .https:
            throw ThalovantUnsupportedProtocolError(
                "The HTTPS data-plane transport is not supported by the Swift SDK yet; use wss."
            )
        case .mqtt:
            throw ThalovantUnsupportedProtocolError(
                "The MQTT data-plane transport is not supported by the Swift SDK yet; use wss."
            )
        }
        guard identity.endpointFor(.wss) != nil else {
            throw ThalovantUnsupportedProtocolError(
                "WSS is enabled, but the identity does not include a WSS endpoint."
            )
        }
        self.identity = identity
        self.transport = HiveMindWSSTransport(
            identity: identity, userAgent: userAgent, noiseStore: noiseStore, allowCleartext: allowCleartext)
        self.replySettle = replySettle
        self.emptyReplyWait = emptyReplyWait
    }

    /// A client over an already-built transport. The test suite uses it to
    /// drive the request/reply paths against an in-memory hub.
    init(
        identity: ThalovantIdentity,
        transport: any HiveMindBusTransport,
        replySettle: TimeInterval = 0.25,
        emptyReplyWait: TimeInterval = 5
    ) {
        self.identity = identity
        self.transport = transport
        self.replySettle = replySettle
        self.emptyReplyWait = emptyReplyWait
    }

    /// A client for the identity file at `path`. `allowCleartext` as in
    /// `init(identity:hubProtocol:userAgent:replySettle:emptyReplyWait:noiseStore:allowCleartext:)`.
    public static func fromIdentityFile(
        _ path: String, hubProtocol: HubProtocol = .wss, allowCleartext: Bool = false
    ) throws -> ThalovantClient {
        try ThalovantClient(
            identity: ThalovantIdentity.fromFile(path), hubProtocol: hubProtocol, allowCleartext: allowCleartext)
    }

    public func connect(timeout: TimeInterval = 6) async throws {
        try await transport.connect(timeout: timeout)
        linkProof.cameUp()
    }

    public func close() async {
        linkLock.locked { closes += 1 }
        // A caller hanging up ends a waiting send without an error.
        transport.lifetime?.callerHangsUp()
        await transport.disconnect()
    }

    /// Closes the link without counting as the caller hanging up: a
    /// `HubSession` giving up on a client another of its calls may be using.
    func letGo() async {
        linkLock.locked { closes += 1 }
        await transport.disconnect()
    }

    /// Writes one fire-and-forget frame on the link `connect()` just returned,
    /// then waits until the hub is known to hold its session; see `emit`.
    private func publish(_ write: (_ onLink: (LinkLifetime) -> Void) async throws -> Void) async throws {
        try await sendConfirmed(on: transport.lifetime, hungUp: { $0.callerHungUp }, write: write)
    }

    /// Connects and sends one question, once. A link that was up and is down,
    /// or goes before the first byte, is waited for; see `QuestionWait`.
    private func deliverQuestion(
        _ question: QuestionBudget, closesBefore: Int,
        send: @Sendable () async throws -> Void
    ) async throws {
        func closed() -> Bool { linkLock.locked { closes != closesBefore } }
        func pause(after error: Error) async throws {
            guard !closed(), linkProof.holds, questionWorthWaitingFor(error) else { throw error }
            guard let length = question.nextPause(doubting: linkProof) else { throw question.failure(after: error) }
            // Slept in slices, so that close() ends the wait promptly.
            let until = questionClock() + length
            while questionClock() < until {
                let slice = min(0.05, max(0.001, until - questionClock()))
                try await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
                if closed() { throw error }
            }
        }
        while true {
            try Task.checkCancellation()
            let budget = question.sendBy - questionClock()
            guard budget > 0 else {
                if question.window != nil { _ = question.nextPause(doubting: linkProof) }
                throw question.tooLate()
            }
            do {
                try await connect(timeout: budget)
            } catch {
                try await pause(after: error)
                continue
            }
            try Task.checkCancellation()
            if closed() {
                // close() ran while the attempt was connecting.
                await transport.disconnect()
                throw ThalovantConnectionError("The client was closed; the question was not sent.")
            }
            if questionClock() >= question.sendBy {
                question.holdBack()
                throw question.tooLate()
            }
            do {
                // This SDK's own transport asks the place before every write.
                let place = try question.standInLine(gated: transport is HiveMindWSSTransport)
                return try await SendPlace.$current.withValue(place) { try await send() }
            } catch let error as ThalovantConnectionError where error.notSent {
                question.stepOut()
                try await pause(after: error)
            }
        }
    }

    // MARK: Events

    /// Registers a handler for a named bus event, optionally filtered by
    /// correlation ids. Returns a subscription; call `close()` to remove it.
    @discardableResult
    public func on(
        _ eventName: String,
        sessionId: String? = nil,
        requestId: String? = nil,
        handler: @escaping (ThalovantEvent) -> Void
    ) -> ThalovantSubscription {
        let id = transport.addBusHandler { payload in
            guard let event = ThalovantEvent.fromBusPayload(payload), event.name == eventName else { return }
            // The request id decides when both sides carry one: a hub does not
            // echo a client-declared session id, it substitutes its own
            // (observed live on 2026-09-03), so comparing session ids rejected
            // replies the request id had already identified as ours.
            if let requestId, let eventRequest = event.requestId {
                if eventRequest != requestId { return }
            } else if let sessionId, let eventSession = event.sessionId,
                      eventSession != sessionId { return }
            handler(event)
        }
        return ThalovantSubscription { [transport] in
            transport.removeBusHandler(id)
        }
    }

    /// Listens to one of the hive's own frame kinds.
    ///
    /// A hub relays more than this client's conversation: `broadcast` is aimed
    /// down at every child, `propagate` walks the whole hive, `escalate` goes
    /// up to the parent, `intercom` is addressed node to node, and `rendezvous`
    /// is the mailbox peers use to find each other through NAT. See
    /// `hiveKinds`. Returns a subscription; call `close()` to remove it.
    @discardableResult
    public func onHive(
        _ kind: String,
        handler: @escaping (HiveMessage) -> Void
    ) throws -> ThalovantSubscription {
        guard hiveKinds.contains(kind) else {
            // Named rather than silently never firing: subscribing to "bus" or
            // to a typo is the kind of mistake that looks like a quiet hub.
            throw ThalovantRuntimeError(
                "\(kind) is not a hive frame kind; expected one of \(hiveKinds.joined(separator: ", "))."
            )
        }
        let id = transport.addMessageHandler { message in
            guard message.msgType == kind else { return }
            handler(message)
        }
        return ThalovantSubscription { [transport] in transport.removeMessageHandler(id) }
    }

    /// Listens for binary frames: rendered speech, and files.
    ///
    /// This is what a hub sends back for `speak:synth` -- the audio itself, so
    /// a client with no synthesiser can still speak -- and how it hands over a
    /// file. Delivered by subscription and not on a reply, because a binary
    /// frame carries no request id: it cannot be attributed to one `ask`. Its
    /// `utterance` is the only thread back to a turn.
    @discardableResult
    public func onBinary(handler: @escaping (ThalovantBinary) -> Void) -> ThalovantSubscription {
        let id = transport.addMessageHandler { message in
            guard let binary = message.binary else { return }
            handler(binary)
        }
        return ThalovantSubscription { [transport] in transport.removeMessageHandler(id) }
    }

    /// Sends an event across the hive; every node sees it once. Returns on the
    /// terms of `emit`.
    public func propagate(_ eventType: String, data: JSONObject = [:], context: JSONObject = [:]) async throws {
        try await sendHive("propagate", eventType, data: data, context: context)
    }

    /// Sends an event up to the parent node. Returns on the terms of `emit`.
    public func escalate(_ eventType: String, data: JSONObject = [:], context: JSONObject = [:]) async throws {
        try await sendHive("escalate", eventType, data: data, context: context)
    }

    /// Sends an event down to every child of this hub. **Admin only.**
    ///
    /// A hub requires admin standing and the `can_broadcast` grant, and a
    /// client that sends one without them is not answered with an error -- it
    /// is disconnected for misbehaviour. Nothing here can check first: a hub's
    /// HELLO carries its public key, peer name and node id, and nothing about
    /// what this client may do, so a refusal arrives as a closed socket on the
    /// next read. Returns on the terms of `emit`.
    public func broadcast(_ eventType: String, data: JSONObject = [:], context: JSONObject = [:]) async throws {
        try await sendHive("broadcast", eventType, data: data, context: context)
    }

    private func sendHive(
        _ kind: String,
        _ eventType: String,
        data: JSONObject,
        context: JSONObject
    ) async throws {
        try await connect()
        // Nested on purpose: a hub reads message.payload as a HiveMessage of its
        // own and rewrites the route on it, so a flat frame loses the route.
        let inner: JSONObject = [
            "msg_type": .string("bus"),
            "payload": .object([
                "type": .string(eventType),
                "data": .object(data),
                "context": .object(contextWithIdentityMetadata(context)),
            ]),
        ]
        try await publish {
            try await transport.sendHiveFrame(HiveMessage(msgType: kind, payload: inner), onLink: $0)
        }
    }

    /// Emits a bus event to the hub, without waiting for an answer to it.
    ///
    /// Returning means two things: the event was written to the link, and the
    /// hub holds the session it was written on. The second is not a given on a
    /// link opened a moment ago. After an XX handshake (the first connection
    /// with a key, or a key the hub has not pinned) the hub's refusal arrives
    /// only as a close, after this side is done. So on a link whose hub has not
    /// sent anything yet, this waits for that close or for the 750 ms in which
    /// a close is still a refusal, counted from the end of the handshake. The
    /// event itself goes out at once. A link past that, one the hub has spoken
    /// on and one opened with KK add no wait.
    ///
    /// Throws `ThalovantConnectionError` of kind `.refused` when the hub
    /// refused the link, with `clientKeyRejected` set when it refused this
    /// client's key, and of kind `.other` when the link ended some other way
    /// before the hub confirmed the session. The event did not reach the hub's
    /// bus in the first case and may not have in the second. It is never
    /// written a second time.
    ///
    /// What returning cannot say: what the hub did with the event. One it drops
    /// or denies, a link that dies with the bytes on the way, and a refusal
    /// later than the window all look like success here; use `ask` when an
    /// answer matters. Calling `close()` while this waits makes it return at
    /// once, unless the hub had refused by then. Cancelling the task throws
    /// `CancellationError`; an event already being written still goes out.
    public func emit(_ eventType: String, data: JSONObject = [:], context: JSONObject = [:]) async throws {
        try await emit(eventType, data: data, context: context, dials: true)
    }

    /// `emit`; with `dials` false, only on the link that is up, for a
    /// `HubSession` that may have left this client meanwhile.
    func emit(_ eventType: String, data: JSONObject, context: JSONObject, dials: Bool) async throws {
        guard dials || transport.connected else {
            throw ThalovantConnectionError("The hub link ended before the message was sent.")
        }
        guard eventType == ThalovantEvents.recognizerLoopUtterance else {
            if dials { try await connect() }
            try await publish {
                try await transport.emitBus(
                    type: eventType, data: data, context: contextWithIdentityMetadata(context), onLink: $0)
            }
            return
        }
        // A fire-and-forget utterance: nothing will wait on it, but the hub may
        // refuse it, and that refusal carries no request id.
        //
        // Recorded once the connection is up and immediately before the
        // publish. Connecting can wait on a transport and its handshake, and
        // starting the window there would spend the grace on it -- leaving a
        // denial to land after it, where an unrelated ask would take it. A
        // connect that fails publishes nothing, so it records nothing.
        //
        // A publish that throws keeps its record: a transport can fail after
        // the hub already holds the frame, and the hub refuses what it holds. A
        // record that need not have been there costs one ask its deadline; a
        // missing one ends a question the hub never refused.
        if dials { try await connect() }
        let sent = recordUntrackedSend()
        do {
            try await publish {
                try await transport.emitBus(
                    type: eventType, data: data, context: contextWithIdentityMetadata(context), onLink: $0)
            }
        } catch let failure as ThalovantConnectionError where failure.unsendable {
            forgetUntrackedSend(sent)
            throw failure
        }
    }

    /// Sends an utterance without waiting for a reply. Returns on the terms of
    /// `emit`.
    public func sendUtterance(
        _ text: String,
        lang: String = "en-us",
        context: JSONObject = [:],
        sessionId: String? = nil,
        requestId: String? = nil
    ) async throws {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw ThalovantRuntimeError("sendUtterance() requires a non-empty text prompt.")
        }
        let correlated = contextWithCorrelation(
            context,
            sessionId: sessionId ?? newSessionId(),
            siteId: identity.siteId,
            lang: lang,
            requestId: requestId ?? newRequestId()
        )
        try await emit(ThalovantEvents.recognizerLoopUtterance, data: utterancePayload(text: prompt, lang: lang), context: correlated)
    }

    // MARK: Ask

    /// Sends an utterance and aggregates the correlated `speak` replies into a
    /// single `ThalovantReply`, using the request id for correlation.
    ///
    /// A request the hub marks handled with no speech and no failure, as a
    /// "stop" ends, throws `ThalovantTimeoutError` of kind `.noReply`. A hub
    /// that never says it finished is never `.noReply`: speech or a failure
    /// event still gives the reply or that failure, and with neither the
    /// deadline throws a `ThalovantTimeoutError` of kind `.other`.
    public func ask(
        _ text: String,
        timeout: TimeInterval? = nil,
        lang: String = "en-us",
        context: JSONObject = [:],
        sessionId: String? = nil,
        requestId: String? = nil,
        replySettle: TimeInterval? = nil,
        emptyReplyWait: TimeInterval? = nil
    ) async throws -> ThalovantReply {
        try await askWithin(text, timeout: timeout ?? 12, lang: lang, context: context,
            sessionId: sessionId, requestId: requestId, replySettle: replySettle,
            emptyReplyWait: emptyReplyWait, implicit: timeout == nil)
    }

    func askWithin(_ text: String, timeout: TimeInterval, lang: String, context: JSONObject,
        sessionId: String?, requestId: String?, replySettle: TimeInterval?,
        emptyReplyWait: TimeInterval?, implicit: Bool,
        sessionClosed: @escaping @Sendable () -> Bool = { false },
        question: QuestionBudget? = nil) async throws -> ThalovantReply {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw ThalovantRuntimeError("ask() requires a non-empty text prompt.")
        }
        try validateRuntimeTimeout(timeout)
        let emptyReplyWait = emptyReplyWait ?? self.emptyReplyWait
        let replySettle = replySettle ?? self.replySettle
        guard emptyReplyWait.isFinite, emptyReplyWait >= 0, replySettle.isFinite, replySettle >= 0 else {
            throw ThalovantRuntimeError("Reply waits must be finite and non-negative.")
        }
        try Task.checkCancellation()
        let started = ProcessInfo.processInfo.systemUptime
        let state = AskState(utterancesInFlight: { [weak self] in self?.utterancesInFlight() ?? (1, 0, 0) })
        @Sendable func remaining() -> TimeInterval { max(0, timeout + state.grace - (ProcessInfo.processInfo.systemUptime - started)) }
        let requestId = requestId ?? newRequestId()
        let correlation = try reserveRuntimeID(requestId, query: false)
        defer { correlation.close() }
        let sessionId = sessionId ?? newSessionId()
        let correlatedContext = contextWithCorrelation(
            continueConversation(contextWithIdentityMetadata(context), sessionId: sessionId),
            sessionId: sessionId,
            siteId: identity.siteId,
            lang: lang,
            requestId: requestId
        )
        let handlerId = transport.addBusHandler { [weak self] payload in
            guard let event = ThalovantEvent.fromBusPayload(payload) else { return }
            // The end of the turn is the one place a hub states what the
            // conversation now is, and it keeps none of it for a named session.
            // Recorded before `process` wakes the ask: a turn with nothing said
            // throws, the link is kept, and the next ask must carry this.
            if event.name == ThalovantEvents.utteranceHandled, event.requestId == requestId {
                var session: [String: JSONValue]?
                if case .object(let existing)? = event.context["session"] { session = existing }
                // Both ids in one call: a satellite reuses its own, and a
                // reply's `sessionId` -- the first non-empty *event* id -- is
                // what an ordinary caller is handed. Filed separately they aged
                // and were evicted separately, so with the cache full the
                // second could evict the first.
                var keys = [sessionId]
                if let answeredWith = event.sessionId, !answeredWith.isEmpty,
                   answeredWith != sessionId {
                    keys.append(answeredWith)
                }
                self?.rememberConversation(keys, session: session)
            }
            state.process(event, requestId: requestId)
        }
        defer { transport.removeBusHandler(handlerId) }

        // Keep I/O ownership in its task while the caller waits on correlated progress.
        // Cancellation stops the caller wait; an admitted physical write keeps its own lifetime.
        let closesBefore = linkLock.locked { closes }
        let question = question ?? QuestionBudget(deadline: started + timeout)
        let operation = Task {
            do {
                try await self.deliverQuestion(question, closesBefore: closesBefore) {
                    if implicit { state.admit(until: started + timeout) }
                    try await self.transport.emitBus(type: ThalovantEvents.recognizerLoopUtterance,
                        data: utterancePayload(text: prompt, lang: lang), context: correlatedContext, onLink: { _ in })
                }
            } catch { state.failOperation(error, deadline: started + timeout + state.grace, replySettle: replySettle, emptyReplyWait: emptyReplyWait) }
        }
        // Only a queued command can hold the session beyond its usual
        // deadline. A new peer cannot collect that command's reply.
        let monitor = Task {
            try await state.queuedGate.wait(timeout: nil, timeoutError: nil)
            while !Task.isCancelled {
                if sessionClosed() || !self.transport.connected {
                    state.endDisconnectedWait()
                    return
                }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { question.leaveLine(); operation.cancel(); monitor.cancel() }
        do {
            let initial = state.grace == 0
            do {
                try await state.progressGate.wait(timeout: remaining(),
                    timeoutError: ThalovantTimeoutError("Hub did not finish handling the utterance within the request budget."))
            } catch is ThalovantTimeoutError where initial && state.grace > 0 {
                try await state.progressGate.wait(timeout: remaining(),
                    timeoutError: ThalovantTimeoutError("Hub did not finish handling the utterance within the request budget."))
            }
        } catch is ThalovantTimeoutError {
            let snapshot = state.snapshot()
            if snapshot.fragments.isEmpty && snapshot.failureEvent == nil && snapshot.softFailureEvent == nil && snapshot.operationFailure == nil {
                throw ThalovantTimeoutError("Hub did not finish handling the utterance within the request budget.")
            }
        }
        func bounded(_ window: TimeInterval, since: TimeInterval?) -> TimeInterval {
            min(remaining(), max(0, window - (since.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)))
        }
        let afterProgress = state.snapshot()
        if afterProgress.fragments.isEmpty && afterProgress.failureEvent == nil && afterProgress.operationFailure == nil {
            try await state.replyGate.wait(timeout: bounded(emptyReplyWait, since: afterProgress.emptyStartedAt), timeoutError: nil)
        }
        // Settling is optional and shares the original budget. Hard failure wakes it immediately.
        let afterEmpty = state.snapshot()
        if afterEmpty.failureEvent == nil && afterEmpty.operationFailure == nil && !afterEmpty.fragments.isEmpty {
            try await state.terminalGate.wait(timeout: bounded(replySettle, since: afterEmpty.firstSpeechAt), timeoutError: nil)
        }
        try Task.checkCancellation()

        let final = state.snapshot()
        if let error = final.operationFailure { throw error }
        // A soft intent-miss becomes the surfaced failure only if no reply (not
        // even a fallback) arrived; a reply means a fallback recovered the turn.
        let effectiveFailure = final.failureEvent ?? (final.fragments.isEmpty ? final.softFailureEvent : nil)
        if effectiveFailure == nil && final.fragments.isEmpty {
            // Only the hub can say the turn is over. A deadline that passes
            // ends the collection too, and that is a hub that never answered.
            guard final.hubFinished else {
                throw ThalovantTimeoutError("Hub did not finish handling the utterance within the request budget.")
            }
            throw ThalovantTimeoutError(
                "Hub handled the utterance but did not emit a speak reply within \(Int(emptyReplyWait * 1000))ms.",
                kind: .noReply
            )
        }
        if let failure = effectiveFailure, final.fragments.isEmpty {
            // Typed: a refusal, a question the hub has nothing for, and a fault
            // need three different sentences.
            throw Refusal.error(for: failure)
        }
        let replyText = final.fragments.joined(separator: " ")
        return ThalovantReply(
            text: replyText,
            displayText: stripSsml(replyText),
            utterances: final.fragments,
            handled: effectiveFailure == nil,
            ok: effectiveFailure == nil,
            sessionId: final.responseSessionId ?? sessionId,
            requestId: requestId,
            events: final.events,
            failureEvent: effectiveFailure,
            droppedMedia: final.droppedMedia
        )
    }

    // MARK: Intents

    /// Everything the hub can be asked, per language, grouped by skill.
    ///
    /// Read from the runtime's intent manifest over this session, so no
    /// control-plane credential is involved. Each intent carries the sentences
    /// a person says to reach it, as the skill wrote them, `{slot}`
    /// placeholders included. `languages` defaults to `en-us`.
    ///
    /// Throws `ThalovantPolicyDeniedError` when the hub refuses the query and
    /// `options.fallback` is off; with it on (the default), a hub allowed for
    /// only the engines' manifests yields intent names with `source` set to
    /// `.engineManifests` and `denied` naming the refused query.
    public func intents(
        languages: [String]? = nil,
        options: IntentInventoryOptions = IntentInventoryOptions()
    ) async throws -> HubIntentInventory {
        let chosen = languages.flatMap { $0.isEmpty ? nil : $0 } ?? [defaultIntentLanguage]
        return try await intentInventory(languages: chosen, options: options)
    }

    /// The hub's intent manifest for one language, one row per registration
    /// (`ovos.intent.list`). `lang` defaults to `en-us`.
    public func listIntents(
        lang: String? = nil,
        options: ListIntentsOptions = ListIntentsOptions()
    ) async throws -> [IntentRegistration] {
        try await listIntentRegistrations(lang: lang ?? defaultIntentLanguage, options: options)
    }

    /// The registrations behind one intent in one language, sentences included
    /// (`ovos.intent.describe`). Empty for a registration the hub does not
    /// know. `lang` defaults to `en-us`.
    public func describeIntent(
        skillId: String,
        intentName: String,
        lang: String? = nil,
        options: DescribeIntentOptions = DescribeIntentOptions()
    ) async throws -> [IntentDefinition] {
        try await describeIntentDefinitions(
            skillId: skillId,
            intentName: intentName,
            lang: lang ?? defaultIntentLanguage,
            options: options
        )
    }

    private func contextWithIdentityMetadata(_ context: JSONObject) -> JSONObject {
        guard !identity.metadata.isEmpty else { return context }
        var merged = identity.metadata
        if let existing = context["metadata"]?.objectValue {
            for (key, value) in existing {
                merged[key] = value
            }
        }
        var next = context
        next["metadata"] = .object(merged)
        return next
    }
}

/// Accumulates correlated events for one `ask()` call.
final class AskState: @unchecked Sendable {
    /// Asks, queries and recent fire-and-forget utterances, for a denial the
    /// hub could not correlate. One ask and nothing else is what a lone
    /// collector is: the tests that build one directly mean exactly that.
    let utterancesInFlight: () -> (asks: Int, queries: Int, sends: Int)

    init(utterancesInFlight: @escaping () -> (asks: Int, queries: Int, sends: Int) = { (1, 0, 0) }) {
        self.utterancesInFlight = utterancesInFlight
    }

    struct Snapshot {
        let fragments: [String]
        let events: [ThalovantEvent]
        let failureEvent: ThalovantEvent?
        let softFailureEvent: ThalovantEvent?
        let handled: Bool
        /// The hub itself said the turn is over (`ovos.utterance.handled`).
        /// `handled` is also set by a failure that ends the collection.
        let hubFinished: Bool
        let operationFailure: Error?
        let responseSessionId: String?
        let firstSpeechAt: TimeInterval?
        let emptyStartedAt: TimeInterval?
        let droppedMedia: Int
    }

    private let lock = NSLock()
    private var fragments: [String] = []
    private var events: [ThalovantEvent] = []
    private var mediaBudget = ReplyMediaBudget()
    private var failureEvent: ThalovantEvent?
    // An intent miss (ovos.intent.unmatched / complete_intent_failure) is a SOFT
    // failure: it ends phase 1 promptly but still allows the empty-reply grace
    // period for a fallback skill to answer. Only surfaced if no reply arrives.
    private var softFailureEvent: ThalovantEvent?
    private var handled = false
    private var hubFinished = false
    private var firstSpeechAt: TimeInterval?, emptyStartedAt: TimeInterval?
    private var operationFailure: Error?
    private var responseSessionId: String?

    private var admittedUntil: TimeInterval = 0
    private var queued = false
    func admit(until deadline: TimeInterval) { lock.locked { admittedUntil = deadline } }
    let queuedGate = AsyncGate()
    func endDisconnectedWait() {
        lock.locked {
            guard queued, events.isEmpty, operationFailure == nil, failureEvent == nil else { return }
            operationFailure = ThalovantConnectionError("Hub disconnected during recovery.")
            progressGate.open(); replyGate.open(); terminalGate.open()
        }
    }
    var grace: TimeInterval { lock.locked { queued ? 45 : 0 } }

    /// Opens when the utterance is handled or the first fragment arrives.
    let progressGate = AsyncGate()
    /// Opens when the first speak fragment arrives.
    let replyGate = AsyncGate()
    let terminalGate = AsyncGate()

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(fragments: fragments, events: events, failureEvent: failureEvent, softFailureEvent: softFailureEvent, handled: handled, hubFinished: hubFinished, operationFailure: operationFailure, responseSessionId: responseSessionId, firstSpeechAt: firstSpeechAt, emptyStartedAt: emptyStartedAt, droppedMedia: mediaBudget.dropped)
    }

    /// Correlation rule (mirrors the Node SDK): only events carrying the
    /// matching request id participate in the reply -- except the one reply the
    /// hub cannot correlate. A denial carries no request id, only the type it
    /// refused, and dropping it here turned a refusal the hub made at once into
    /// a full timeout.
    func process(_ event: ThalovantEvent, requestId: String) {
        if event.name == ThalovantEvents.policyDenied {
            let counts = utterancesInFlight()
            guard Refusal.belongsToAsk(
                requestId: event.requestId,
                ownRequestId: requestId,
                deniedType: event.data["denied_type"]?.stringValue,
                asksInFlight: counts.asks,
                queriesInFlight: counts.queries,
                sendsInFlight: counts.sends
            ) else { return }
        } else {
            guard event.requestId == requestId else { return }
        }
        lock.lock()
        defer { lock.unlock() }
        guard failureEvent == nil && operationFailure == nil else { return }
        if event.name == "thalovant.runtime.waiting" {
            if events.isEmpty, event.context["thalovant_interim"] == .bool(true),
               ProcessInfo.processInfo.systemUptime < admittedUntil { queued = true; queuedGate.open() }
            return
        }
        guard mediaBudget.accept(event) else { return }
        switch event.name {
        case ThalovantEvents.audioQueue:
            events.append(event)
        case ThalovantEvents.speak, ThalovantEvents.ovosUtteranceSpeak:
            events.append(event)
            let normalized = normalizeFragment(event.text)
            if !normalized.isEmpty && fragments.last != normalized {
                if firstSpeechAt == nil { firstSpeechAt = ProcessInfo.processInfo.systemUptime }
                fragments.append(normalized); replyGate.open(); progressGate.open()
            }
        case ThalovantEvents.utteranceHandled:
            if emptyStartedAt == nil { emptyStartedAt = ProcessInfo.processInfo.systemUptime }
            events.append(event); handled = true; hubFinished = true; progressGate.open()
        case ThalovantEvents.intentFailure, ThalovantEvents.intentUnmatched:
            if emptyStartedAt == nil { emptyStartedAt = ProcessInfo.processInfo.systemUptime }
            events.append(event); softFailureEvent = event; handled = true; progressGate.open()
        case ThalovantEvents.policyDenied, ThalovantEvents.queryTimeout:
            events.append(event); failureEvent = event; handled = true
            progressGate.open(); replyGate.open(); terminalGate.open()
        default: return
        }
        if responseSessionId == nil, let id = event.sessionId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { responseSessionId = id }
    }

    func failOperation(_ error: Error, deadline: TimeInterval, replySettle: TimeInterval, emptyReplyWait: TimeInterval) {
        guard !(error is CancellationError) else { return }
        lock.locked {
            let phaseEnd = firstSpeechAt.map { $0 + replySettle } ?? emptyStartedAt.map { $0 + emptyReplyWait } ?? deadline
            guard failureEvent == nil, operationFailure == nil,
                  ProcessInfo.processInfo.systemUptime < min(deadline, phaseEnd) else { return }
            operationFailure = error
            progressGate.open(); replyGate.open(); terminalGate.open()
        }
    }

    private func normalizeFragment(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
