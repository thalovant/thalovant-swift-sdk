import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A HiveMind wire frame. Field names and null placeholders match the frames
/// produced by the Node SDK's WSS transport byte-for-byte in structure:
/// `msg_type`, `payload`, `metadata`, `route`, `node`, `target_site_id`,
/// `target_pubkey`, `source_peer` are always present.
public struct HiveMessage: Codable, Equatable, Sendable {
    public var msgType: String
    public var payload: JSONObject
    public var metadata: JSONObject
    public var route: [JSONValue]
    public var node: String?
    public var targetSiteId: String?
    public var targetPubkey: String?
    public var sourcePeer: String?
    /// Set only on a BINARY frame, whose payload is bytes rather than JSON.
    /// Not part of the wire encoding: there is no JSON shape for it.
    public var binary: ThalovantBinary?

    enum CodingKeys: String, CodingKey {
        case msgType = "msg_type"
        case payload
        case metadata
        case route
        case node
        case targetSiteId = "target_site_id"
        case targetPubkey = "target_pubkey"
        case sourcePeer = "source_peer"
    }

    public init(
        msgType: String,
        payload: JSONObject,
        metadata: JSONObject = [:],
        route: [JSONValue] = [],
        node: String? = nil,
        targetSiteId: String? = nil,
        targetPubkey: String? = nil,
        sourcePeer: String? = nil
    ) {
        self.msgType = msgType
        self.payload = payload
        self.metadata = metadata
        self.route = route
        self.node = node
        self.targetSiteId = targetSiteId
        self.targetPubkey = targetPubkey
        self.sourcePeer = sourcePeer
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.msgType = try container.decode(String.self, forKey: .msgType)
        self.payload = try container.decodeIfPresent(JSONObject.self, forKey: .payload) ?? [:]
        self.metadata = try container.decodeIfPresent(JSONObject.self, forKey: .metadata) ?? [:]
        self.route = try container.decodeIfPresent([JSONValue].self, forKey: .route) ?? []
        self.node = try container.decodeIfPresent(String.self, forKey: .node)
        self.targetSiteId = try container.decodeIfPresent(String.self, forKey: .targetSiteId)
        self.targetPubkey = try container.decodeIfPresent(String.self, forKey: .targetPubkey)
        self.sourcePeer = try container.decodeIfPresent(String.self, forKey: .sourcePeer)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(msgType, forKey: .msgType)
        try container.encode(payload, forKey: .payload)
        try container.encode(metadata, forKey: .metadata)
        try container.encode(route, forKey: .route)
        // Explicit nulls: the runtime expects these keys on every frame.
        try container.encode(node, forKey: .node)
        try container.encode(targetSiteId, forKey: .targetSiteId)
        try container.encode(targetPubkey, forKey: .targetPubkey)
        try container.encode(sourcePeer, forKey: .sourcePeer)
    }
}

/// Pure encode/decode helpers for the HiveMind WSS wire protocol.
public enum HiveWire {
    /// The `authorization` credential sent on connect:
    /// `base64("<user agent>:<access key>")`.
    public static func authorization(userAgent: String, accessKey: String) -> String {
        Data("\(userAgent):\(accessKey)".utf8).base64EncodedString()
    }

    /// Appends the `authorization` query parameter to a `ws://`/`wss://` endpoint.
    ///
    /// The credential is the access key in base64, and a URL's query travels
    /// as it is written: over `ws://`, anybody on the path reads it. So a
    /// `ws://` endpoint is refused unless its host is this machine
    /// (`isLoopbackHost`) or `allowCleartext` is true. The refusal is a
    /// `ThalovantConnectionError` with `cleartextRefused` set; it names the
    /// host and nothing else of the address. `wss://` is never refused here.
    public static func authorizedEndpoint(
        _ endpoint: String, authorization: String, allowCleartext: Bool = false
    ) throws -> URL {
        guard var components = URLComponents(string: endpoint),
            let scheme = components.scheme?.lowercased(),
            ["ws", "wss"].contains(scheme)
        else {
            throw ThalovantConnectionError("WSS endpoint must start with ws:// or wss://.")
        }
        if scheme == "ws", !allowCleartext, !isLoopbackHost(components.host) {
            throw ThalovantConnectionError.cleartextRefused(host: components.host)
        }
        var queryItems = (components.queryItems ?? []).filter { $0.name != "authorization" }
        queryItems.append(URLQueryItem(name: "authorization", value: authorization))
        components.queryItems = queryItems
        guard let url = components.url else {
            throw ThalovantConnectionError("WSS endpoint is not a valid URL: \(endpoint)")
        }
        return url
    }

    /// `host` without the brackets a URL puts around an IPv6 address:
    /// Foundation hands them back on some platforms and not on others.
    static func bareHost(_ host: String?) -> String {
        guard let host else { return "" }
        guard host.hasPrefix("["), host.hasSuffix("]") else { return host }
        return String(host.dropFirst().dropLast())
    }

    /// Whether `host` is this machine: `localhost` in any letter case, an IPv4
    /// address in 127.0.0.0/8 written as four plain decimal numbers, or the
    /// IPv6 address `::1`, however it is spelled, with or without brackets.
    ///
    /// Nothing is resolved, and nothing else counts: not `localhost.`, not a
    /// name under `.localhost`, not `127.1` or a number with a leading zero,
    /// not `::ffff:127.0.0.1`, not an address with a zone. A spelling this
    /// does not know is refused in cleartext, which is the safe side.
    static func isLoopbackHost(_ host: String?) -> Bool {
        let name = bareHost(host).lowercased()
        if name == "localhost" { return true }
        if name.contains(":") { return isIPv6Loopback(name) }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "127" else { return false }
        return parts.allSatisfy { part in
            let digits = Array(part.utf8)
            guard (1...3).contains(digits.count), digits.allSatisfy({ (48...57).contains($0) }),
                  digits.count == 1 || digits[0] != 48 else { return false }
            return digits.reduce(0) { $0 * 10 + Int($1) - 48 } <= 255
        }
    }

    /// Whether `name`, in lower case, is a spelling of `::1`. `inet_pton` only
    /// reads the text: it asks no resolver.
    private static func isIPv6Loopback(_ name: String) -> Bool {
        guard name.utf8.allSatisfy({ "0123456789abcdef:".utf8.contains($0) }) else { return false }
        var address = in6_addr()
        guard inet_pton(AF_INET6, name, &address) == 1 else { return false }
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        return bytes == [UInt8](repeating: 0, count: 15) + [1]
    }

    /// Application HELLO, sent encrypted after the v3 Noise handshake.
    public static func helloMessage(siteId: String, publicKey: String?, sessionId: String) -> HiveMessage {
        HiveMessage(
            msgType: "hello",
            payload: [
                "pubkey": .string(publicKey ?? ""),
                "session": .object(["session_id": .string(sessionId)]),
                "site_id": .string(siteId),
            ]
        )
    }

    /// A `bus` frame carrying a `{type, data, context}` event payload.
    public static func busMessage(type: String, data: JSONObject, context: JSONObject) -> HiveMessage {
        HiveMessage(
            msgType: "bus",
            payload: [
                "type": .string(type),
                "data": .object(data),
                "context": .object(context),
            ]
        )
    }

    /// Serializes a frame for the socket. When `encrypt` is set and a crypto
    /// key is available the JSON is wrapped in the AES-128-GCM envelope.
    public static func encode(_ message: HiveMessage, cryptoKey: String? = nil, encrypt: Bool = false) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let serialized = String(decoding: try encoder.encode(message), as: UTF8.self)
        guard encrypt, let cryptoKey, ThalovantCrypto.runtimeKey(cryptoKey) != nil else {
            return serialized
        }
        return try ThalovantCrypto.encryptJSON(key: cryptoKey, plaintext: serialized)
    }

    /// Parses an incoming text frame, transparently decrypting `{"ciphertext": ...}`
    /// envelopes when a crypto key is available.
    public static func decode(text: String, cryptoKey: String? = nil) throws -> HiveMessage {
        let object: JSONObject
        do {
            object = try ThalovantJSON.decodeObject(text)
        } catch {
            throw ThalovantConnectionError("HiveMind frame is not valid JSON.")
        }
        if object["ciphertext"] != nil, let cryptoKey {
            let plaintext = try ThalovantCrypto.decryptJSON(key: cryptoKey, envelope: object)
            return try JSONDecoder().decode(HiveMessage.self, from: Data(plaintext.utf8))
        }
        return try JSONDecoder().decode(HiveMessage.self, from: Data(text.utf8))
    }

    /// Parses an incoming binary frame by treating it as UTF-8 JSON.
    public static func decode(data: Data, cryptoKey: String? = nil) throws -> HiveMessage {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ThalovantConnectionError("HiveMind binary frame is not UTF-8 JSON.")
        }
        return try decode(text: text, cryptoKey: cryptoKey)
    }

    /// True when a `handshake`/`shake` payload is a preshared-key challenge
    /// Retained only for callers handling legacy v2 frames; WSS uses v3 Noise.
    public static func isPresharedKeyHandshake(_ payload: JSONObject) -> Bool {
        isTruthy(payload["preshared_key"])
            && !isTruthy(payload["handshake"])
            && !isTruthy(payload["envelope"])
    }

    private static func isTruthy(_ value: JSONValue?) -> Bool {
        switch value {
        case nil, .some(.null):
            return false
        case .some(.bool(let flag)):
            return flag
        case .some(.integer(let number)):
            return number != 0
        case .some(.number(let number)):
            return number != 0
        case .some(.string(let text)):
            return !text.isEmpty
        case .some(.array), .some(.object):
            return true
        }
    }
}
