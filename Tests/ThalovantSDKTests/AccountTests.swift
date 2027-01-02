import Foundation
import XCTest

@testable import ThalovantSDK

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `getProfile()` and `listClients(...)` against the Python reference
/// (`get_profile`, `list_clients` in thalovant-python-sdk `control.py`): the
/// same method, path, query, token and errors. The profile is typed by the four
/// fields the reference names; the reference names none of a client list, so that
/// comes back as the API's own object.
final class AccountTests: XCTestCase {
    private var api: ThalovantControlPlane!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        api = ThalovantControlPlane(
            apiURL: "https://api.example.com", accessToken: "token", session: StubURLProtocol.makeSession())
    }

    private func onlyRequest(file: StaticString = #filePath, line: UInt = #line) throws -> StubURLProtocol.RecordedRequest {
        XCTAssertEqual(StubURLProtocol.requests.count, 1, file: file, line: line)
        return try XCTUnwrap(StubURLProtocol.requests.first, file: file, line: line)
    }

    // MARK: getProfile

    func testGetProfileReadsWhatIsInsideData() async throws {
        StubURLProtocol.enqueue(.init(body: """
            {"data":{"id":"user-1","email":"zoe.berube@example.com","display_name":"Zoé Bérubé",\
            "role":"owner","plan":"free"}}
            """))
        let profile = try await api.getProfile()
        XCTAssertEqual(profile.id, "user-1")
        XCTAssertEqual(profile.email, "zoe.berube@example.com")
        XCTAssertEqual(profile.displayName, "Zoé Bérubé")
        XCTAssertEqual(profile.role, "owner")
        // What is inside `data`, whole: a field this SDK does not name stays.
        XCTAssertEqual(profile.raw["plan"]?.stringValue, "free")
        XCTAssertNil(profile.raw["data"])

        let request = try onlyRequest()
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.url.absoluteString, "https://api.example.com/v1/users/profile")
        XCTAssertEqual(request.header("Authorization"), "Bearer token")
        XCTAssertEqual(request.header("Accept"), "application/json")
        XCTAssertNil(request.header("Content-Type"))
        XCTAssertTrue(request.body?.isEmpty ?? true)
    }

    func testGetProfileReturnsTheAnswerItselfWithoutADataObject() async throws {
        for body in [
            #"{"id":"user-2","email":"noel.lefevre@example.com","display_name":"Noël Lefèvre","role":"member"}"#,
            #"{"id":"user-2","email":"noel.lefevre@example.com","display_name":"Noël Lefèvre","role":"member","data":null}"#,
            #"{"id":"user-2","email":"noel.lefevre@example.com","display_name":"Noël Lefèvre","role":"member","data":[]}"#,
        ] {
            StubURLProtocol.enqueue(.init(body: body))
            let profile = try await api.getProfile()
            XCTAssertEqual(profile.id, "user-2", body)
            XCTAssertEqual(profile.displayName, "Noël Lefèvre", body)
            XCTAssertEqual(profile.role, "member", body)
        }
    }

    func testGetProfileLeavesAMissingOrOddFieldNil() async throws {
        StubURLProtocol.enqueue(.init(body: #"{"data":{"id":42,"email":null,"role":"owner"}}"#))
        let profile = try await api.getProfile()
        XCTAssertNil(profile.id)
        XCTAssertNil(profile.email)
        XCTAssertNil(profile.displayName)
        XCTAssertEqual(profile.role, "owner")
        XCTAssertEqual(profile.raw["id"]?.intValue, 42)

        // An empty answer is an empty profile, as the reference's empty dict.
        StubURLProtocol.enqueue(.init(body: " "))
        let empty = try await api.getProfile()
        XCTAssertEqual(empty, AccountProfile(json: [:]))
    }

    func testGetProfileMapsErrorsAsEveryAuthorizedRead() async throws {
        StubURLProtocol.enqueue(.init(status: 401, body: #"{"detail":"Invalid token"}"#))
        do {
            _ = try await api.getProfile()
            XCTFail("expected a 401")
        } catch let error as ThalovantApiError {
            XCTAssertEqual(error.statusCode, 401)
            XCTAssertEqual(error.kind, .auth)
        }

        StubURLProtocol.enqueue(.init(body: "[1, 2]"))
        do {
            _ = try await api.getProfile()
            XCTFail("expected a shape error")
        } catch let error as ThalovantApiError {
            XCTAssertEqual(error.message, "Thalovant API returned an unexpected response shape.")
        }
    }

    func testGetProfileNeedsATokenAndSendsNothingWithoutOne() async throws {
        let anonymous = ThalovantControlPlane(apiURL: "https://api.example.com", session: StubURLProtocol.makeSession())
        do {
            _ = try await anonymous.getProfile()
            XCTFail("expected a missing token")
        } catch let error as ThalovantApiError {
            XCTAssertEqual(error.message, "Missing Thalovant API access token.")
        }
        do {
            _ = try await anonymous.listClients()
            XCTFail("expected a missing token")
        } catch let error as ThalovantApiError {
            XCTAssertEqual(error.message, "Missing Thalovant API access token.")
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    // MARK: listClients

    func testListClientsSendsOnlyTheLimitAndReturnsTheAnswerWhole() async throws {
        // The reference names no field of the answer, so these are made up: the
        // test only shows that the object comes back as it was sent.
        let body = #"{"made_up_rows":[{"id":"c-1","name":"Cuisine de Zoé Bérubé","nested":{"kept":true}}],"made_up_next":null}"#
        StubURLProtocol.enqueue(.init(body: body))
        let answer = try await api.listClients()
        XCTAssertEqual(answer, try ThalovantJSON.decodeObject(body))
        let request = try onlyRequest()
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.url.absoluteString, "https://api.example.com/v1/clients?limit=100")
        XCTAssertEqual(request.header("Authorization"), "Bearer token")
        XCTAssertTrue(request.body?.isEmpty ?? true)
    }

    func testListClientsSendsEveryFilterUnderTheReferenceNames() async throws {
        _ = try await api.listClients(
            hubId: "hub-1", limit: 25, cursor: "page=2&x", ownerId: "Zoé Bérubé", includeSpec: false)
        let url = try onlyRequest().url
        XCTAssertEqual(url.path, "/v1/clients")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(
            items.map { "\($0.name): \($0.value ?? "")" },
            ["limit: 25", "hub_id: hub-1", "cursor: page=2&x", "owner_id: Zoé Bérubé", "include_spec: false"])
    }

    func testListClientsLeavesBlankFiltersAndADefaultSpecOut() async throws {
        _ = try await api.listClients(hubId: "  ", cursor: "", ownerId: "\n", includeSpec: true)
        XCTAssertEqual(try onlyRequest().url.query, "limit=100")
    }

    func testListClientsMapsErrorsAsEveryAuthorizedRead() async throws {
        StubURLProtocol.enqueue(.init(status: 403, body: #"{"detail":"Insufficient scopes"}"#))
        do {
            _ = try await api.listClients()
            XCTFail("expected a 403")
        } catch let error as ThalovantApiError {
            XCTAssertEqual(error.statusCode, 403)
            XCTAssertEqual(error.kind, .auth)
        }

        StubURLProtocol.enqueue(.init(status: 429, body: #"{"detail":"Too many requests"}"#))
        do {
            _ = try await api.listClients()
            XCTFail("expected a 429")
        } catch let error as ThalovantApiError {
            XCTAssertEqual(error.statusCode, 429)
            XCTAssertEqual(error.kind, .other)
        }
    }

    // MARK: The value

    func testTheProfileRoundTripsAsTheApiSentIt() throws {
        let profile = try JSONDecoder().decode(
            AccountProfile.self, from: Data(#"{"id":"user-1","display_name":"Zoé Bérubé","plan":"free"}"#.utf8))
        XCTAssertEqual(profile.displayName, "Zoé Bérubé")
        let sent = try ThalovantJSON.decodeObject(try JSONEncoder().encode(profile))
        XCTAssertEqual(sent, ["id": "user-1", "display_name": "Zoé Bérubé", "plan": "free"])
    }
}
