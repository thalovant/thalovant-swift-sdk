import Foundation

/// The signed-in account, as `ThalovantControlPlane.getProfile()` returns it.
///
/// Each named field is nil when the answer does not carry it as that type;
/// `raw` is the whole profile, so a field this SDK does not name is not lost.
public struct AccountProfile: Codable, Equatable, Sendable {
    /// The account's id.
    public let id: String?
    /// The address the account signs in with.
    public let email: String?
    /// The name the account shows (`display_name`).
    public let displayName: String?
    /// The account's role.
    public let role: String?
    /// The profile exactly as the API sent it.
    public let raw: JSONObject

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case displayName = "display_name"
        case role
    }

    /// Reads a profile object as the API sends it. Never fails: a field that
    /// is missing, or not a string, is nil.
    public init(json: JSONObject) {
        self.id = json[CodingKeys.id.rawValue]?.stringValue
        self.email = json[CodingKeys.email.rawValue]?.stringValue
        self.displayName = json[CodingKeys.displayName.rawValue]?.stringValue
        self.role = json[CodingKeys.role.rawValue]?.stringValue
        self.raw = json
    }

    /// Decodes the profile object itself (not the `data` envelope around it).
    public init(from decoder: Decoder) throws {
        self.init(json: try decoder.singleValueContainer().decode(JSONObject.self))
    }

    /// Encodes `raw`: the profile as the API sent it.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

extension ThalovantControlPlane {

    // MARK: Account

    /// `GET /v1/users/profile`: the signed-in account (`id`, `email`,
    /// `display_name`, `role`).
    ///
    /// The API wraps the profile in `data`; this returns what is inside, or
    /// the answer itself when it carries no `data` object. It needs the
    /// access token, and fails as every other authorized read does: a
    /// `ThalovantApiError` of kind `.auth` for a 401, `.unreachable` when the
    /// API cannot be reached.
    public func getProfile() async throws -> AccountProfile {
        let body = try await requestObject("GET", "/v1/users/profile")
        return AccountProfile(json: body["data"]?.objectValue ?? body)
    }
}
