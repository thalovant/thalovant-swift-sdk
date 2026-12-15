import XCTest
@testable import ThalovantSDK

/// thalovant-python-sdk 0.14.2 (`docs/0.14.2-porting.md`, and its follow-ups
/// #124 and #126), as this SDK acknowledges it. Item 3 (intercom error bodies)
/// is not applicable here, and item 4 holds as is: an unreachable API is a
/// `ThalovantApiError` of kind `.unreachable` that keeps no underlying error.
final class Parity0142Tests: XCTestCase {

    // 1. `detail` falls back to `message`, at the top and then inside an object `detail`.

    func testDetailFallsBackToMessage() {
        func detailOf(_ body: String) -> String? {
            ThalovantApiError(message: "refused", statusCode: 409, body: body).detail
        }
        XCTAssertEqual(detailOf(#"{"code":"intercom_urgent_busy","message":"Zoé is already speaking."}"#),
                       "Zoé is already speaking.")
        XCTAssertEqual(detailOf(#"{"detail":{"code":"x","message":"Inside."}}"#), "Inside.")
        // A detail sentence still wins over a message.
        XCTAssertEqual(detailOf(#"{"detail":"The detail.","message":"The message."}"#), "The detail.")
        XCTAssertNil(detailOf(#"{"message":"   "}"#))
    }

    // 2. `fields`: the top list wins even when it names nothing; only names, never values.

    func testFieldsFollowsTheReferenceRule() {
        func fieldsOf(_ body: String) -> [String] {
            ThalovantApiError(message: "refused", statusCode: 422, body: body).fields
        }
        XCTAssertEqual(fieldsOf(#"{"fields":["name",3,"port",null]}"#), ["name", "port"])
        XCTAssertEqual(fieldsOf(#"{"fields":[],"detail":{"fields":["inner"]}}"#), [])
        XCTAssertEqual(fieldsOf(#"{"detail":{"fields":["inner"]}}"#), ["inner"])
        XCTAssertEqual(fieldsOf(#"{"detail":"no list"}"#), [])
        XCTAssertEqual(fieldsOf("not json"), [])
    }

    // 4. An unreachable API keeps no transport cause.

    func testAnUnreachableAPIKeepsNoTransportCause() async throws {
        let plane = ThalovantControlPlane(apiURL: "http://127.0.0.1:1", accessToken: "tok-zoé")
        do {
            _ = try await plane.listHubs()
            XCTFail("an unreachable API answered")
        } catch let error as ThalovantApiError {
            XCTAssertEqual(error.kind, .unreachable)
            XCTAssertNil(error.statusCode)
            XCTAssertFalse(Mirror(reflecting: error).children.contains { $0.value is any Error },
                           "the error keeps the transport error")
        }
    }

    // 5. A native sign-in callback must reach the redirect URI's port (the scheme's default when none is written).

    func testANativeSignInCallbackOnAnotherPortIsNotThisAttempts() throws {
        let begun = try NativeSignIn.begin(clientID: "app", redirectURI: "http://127.0.0.1:41234/cb")
        XCTAssertEqual(begun.code(from: "http://127.0.0.1:41234/cb?code=abc&state=\(begun.state)"), "abc")
        XCTAssertNil(begun.code(from: "http://127.0.0.1:41235/cb?code=abc&state=\(begun.state)"))
        let https = try NativeSignIn.begin(clientID: "app", redirectURI: "https://app.example/cb")
        XCTAssertEqual(https.code(from: "https://app.example:443/cb?code=abc&state=\(https.state)"), "abc")
        XCTAssertNil(https.code(from: "https://app.example:8443/cb?code=abc&state=\(https.state)"))
    }

    // 6. Redaction cuts only `user:password@`, keeps the host as written, and reads lenient spellings.

    func testRedactionCutsOnlyTheUserinfoAndKeepsTheHostAsWritten() {
        let cases: [(String, String)] = [
            ("https://zoe:pw@host.example:99999/x", "https://host.example:99999/x"),
            ("https://zoe:pw@:8443", "https://:8443"),
            ("https://zoe:pw@[::1/x", "https://[::1/x"),
            ("https://zoe:pw@[::1]:8443/x?q=a@b#f", "https://[::1]:8443/x?q=a@b#f"),
            ("//zoe:pw@host.example/x", "//host.example/x"),
            ("wss://a@b:c@host.example/", "wss://host.example/"),
            ("wss://host.example", "wss://host.example"),
            ("wss://host.example/path?next=//x:y@z", "wss://host.example/path?next=//x:y@z"),
            ("not a url, zoe@host", "not a url, zoe@host"),
            // The retry without tabs and newlines cuts only the userinfo: the
            // path's own newline and the scheme's tab stay as written.
            ("ht\ttps://zoe:pw@host.example/a\nb", "ht\ttps://host.example/a\nb"),
            ("https://zoe:\tpw@host.example/a\nb", "https://host.example/a\nb"),
            // A backslash ends the authority of a special scheme only.
            (#"https://zoe:pw@host.example\path@x"#, #"https://host.example\path@x"#),
            (#"mqtt://zoe:pw\@host.example/x"#, "mqtt://host.example/x"),
            (#"mqtts://zoe:pw\@host.example"#, "mqtts://host.example"),
            ("", ""),
        ]
        for (given, expected) in cases {
            XCTAssertEqual(redactedCredentials(given), expected, given)
            XCTAssertEqual(strippingURLUserinfo(given), expected, given)
        }
    }

    func testLenientURLSpellingsLoseTheirCredentialsToo() {
        for given in [
            " https://zoe:sentinel-pw@host.example/x",
            "\thttps://zoe:sentinel-pw@host.example/x",
            "https:/zoe:sentinel-pw@host.example/x",
            #"https:\\zoe:sentinel-pw@host.example/x"#,
            "HTTPS://zoe:sentinel-pw@host.example/x",
            "ht\ttps://zoe:sentinel-pw@host.example/x",
        ] {
            let shown = redactedCredentials(given)
            XCTAssertFalse(shown.contains("sentinel-pw"), "\(given) -> \(shown)")
            XCTAssertFalse(shown.contains("zoe"), "\(given) -> \(shown)")
            XCTAssertTrue(shown.contains("host.example"), "\(given) -> \(shown)")
        }
    }

    func testAnIdentityWithoutSecretsShowsNoUserinfoOfItsHubURL() throws {
        let identity = try ThalovantIdentity(json: [
            "access_key": "k", "password": "p", "crypto_key": "c", "site_id": "bridge",
            "default_master": "wss://zoe:LEAK-MASTER@home.example.com:99999", "default_port": 443,
        ])
        let shown = identity.asJSON(includeSecrets: false)
        XCTAssertEqual(shown["default_master"], .string("wss://home.example.com:99999"))
        XCTAssertFalse("\(shown)".contains("LEAK-MASTER"))
        XCTAssertFalse(identity.description.contains("LEAK-MASTER"))
        XCTAssertFalse(String(reflecting: identity).contains("LEAK-MASTER"))
        XCTAssertFalse("\(Mirror(reflecting: identity).children.map { $0.value })".contains("LEAK-MASTER"))
        // With secrets, the identity is written back exactly.
        XCTAssertEqual(identity.asJSON(includeSecrets: true)["default_master"],
                       .string("wss://zoe:LEAK-MASTER@home.example.com:99999"))
    }
}
