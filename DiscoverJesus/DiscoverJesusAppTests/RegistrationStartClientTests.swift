import XCTest
#if os(iOS)
import AuthenticationServices
#endif
@testable import DiscoverJesus

#if DEBUG
final class RegistrationStartClientTests: XCTestCase {
    private let details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "+1 555 0100")
    private let endpoint = URL(string: "https://api-dev.onebreathpeople.com/api/registration/passkey/options")!
    private let options = """
        {"challengeId":"c6df3280-692c-49dd-a80c-b6f72763f38a","continuation":"opaque",
        "options":{"rp":{"id":"localhost"},"user":{"name":"Alex","displayName":"Alex","id":"AQID"},
        "challenge":"AQIDBAUGBwgJCgsMDQ4PEA",
        "attestation":"none","pubKeyCredParams":[{"type":"public-key","alg":-7}],
        "excludeCredentials":[],"extensions":{},
        "authenticatorSelection":{"residentKey":"required","userVerification":"required"}}}
        """

    @MainActor
    func testPostsDetailsWithoutDuplicateOverride() async throws {
        let client = RegistrationStartClient { request in
            XCTAssertEqual(request.url, self.endpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["name"] as? String, "Alex")
            XCTAssertEqual(json["email"] as? String, "alex@example.com")
            XCTAssertEqual(json["mobile"] as? String, "+1 555 0100")
            XCTAssertEqual(json["confirmDuplicate"] as? Bool, false)
            return (Data(self.options.utf8), self.response(200))
        }

        guard case .ready(let options) = try await client.start(details) else {
            return XCTFail("Expected valid registration options")
        }
        XCTAssertEqual(options.relyingPartyID, "localhost")
        XCTAssertEqual(options.userName, "Alex")
        XCTAssertEqual(options.displayName, "Alex")
        XCTAssertEqual(options.userID, Data([1, 2, 3]))
        XCTAssertEqual(options.challenge, Data(1...16))
        XCTAssertEqual(options.continuation, "opaque")
        XCTAssertTrue(options.supportsPlatformRequest)
    }

    @MainActor
    func testConflictRequiresWarning() async throws {
        let client = RegistrationStartClient { _ in (Data(), self.response(409)) }
        guard case .duplicate = try await client.start(details) else {
            return XCTFail("Expected a duplicate warning")
        }
    }

    @MainActor
    func testInvalidOptionsAndServerFailuresNeverStartRegistration() async {
        let invalidOptions = [
            "{}",
            options.replacingOccurrences(of: "\"continuation\":\"opaque\"", with: "\"continuation\":\"\""),
            options.replacingOccurrences(of: "\"id\":\"AQID\"", with: "\"id\":\"!!!\""),
            options.replacingOccurrences(of: "\"userVerification\":\"required\"", with: "\"userVerification\":\"discouraged\""),
            options.replacingOccurrences(of: "\"residentKey\":\"required\"", with: "\"residentKey\":\"preferred\"")
        ]
        let failures = invalidOptions.map { (200, $0, "The registration service returned an invalid response.") } + [
            (400, "{}", "Check your details and try again."),
            (429, "{}", "Too many registration attempts. Please wait and try again."),
            (503, "{}", "Account registration is not available yet."),
            (500, "{}", "The registration request failed (status 500).")
        ]
        for (status, body, expectedMessage) in failures {
            let client = RegistrationStartClient { _ in (Data(body.utf8), self.response(status)) }
            do {
                _ = try await client.start(details)
                XCTFail("Expected status \(status) to fail")
            } catch {
                XCTAssertEqual(error.localizedDescription, expectedMessage)
            }
        }
    }

    @MainActor
    func testNetworkFailureIsNotTreatedAsNoDuplicate() async {
        let client = RegistrationStartClient { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await client.start(details)
            XCTFail("Expected the network failure to propagate")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    #if os(iOS)
    @MainActor
    func testPlatformRequestMapsValidatedOptionsAndRejectsOtherRelyingParties() async throws {
        let client = RegistrationStartClient { _ in
            (Data(self.options.replacingOccurrences(of: "localhost", with: "onebreathpeople.com").utf8),
             self.response(200))
        }
        guard case .ready(let options) = try await client.start(details) else {
            return XCTFail("Expected registration options")
        }
        let request = try PlatformRegistrationRequest.make(from: options)
        XCTAssertEqual(request.relyingPartyIdentifier, "onebreathpeople.com")
        XCTAssertEqual(request.name, "Alex")
        XCTAssertEqual(request.displayName, "Alex")
        XCTAssertEqual(request.userID, Data([1, 2, 3]))
        XCTAssertEqual(request.challenge, Data(1...16))
        XCTAssertEqual(request.userVerificationPreference, .required)
        XCTAssertEqual(request.attestationPreference, .none)

        let otherClient = RegistrationStartClient { _ in (Data(self.options.utf8), self.response(200)) }
        guard case .ready(let otherOptions) = try await otherClient.start(details) else {
            return XCTFail("Expected registration options")
        }
        XCTAssertThrowsError(try PlatformRegistrationRequest.make(from: otherOptions))
    }

    @MainActor
    func testPlatformRequestRejectsUnsupportedOptions() async throws {
        let valid = options.replacingOccurrences(of: "localhost", with: "onebreathpeople.com")
        let unsupported = [
            valid.replacingOccurrences(of: "\"attestation\":\"none\"", with: "\"attestation\":\"direct\""),
            valid.replacingOccurrences(of: "\"alg\":-7", with: "\"alg\":-257"),
            valid.replacingOccurrences(of: "\"excludeCredentials\":[]", with: "\"excludeCredentials\":[{\"id\":\"AQID\"}]"),
            valid.replacingOccurrences(of: "\"extensions\":{}", with: "\"extensions\":{\"example\":true}"),
            valid.replacingOccurrences(of: "\"residentKey\":\"required\"", with: "\"authenticatorAttachment\":\"cross-platform\",\"residentKey\":\"required\"")
        ]
        for body in unsupported {
            let client = RegistrationStartClient { _ in (Data(body.utf8), self.response(200)) }
            guard case .ready(let options) = try await client.start(details) else {
                return XCTFail("Expected registration options")
            }
            XCTAssertThrowsError(try PlatformRegistrationRequest.make(from: options))
        }
    }
    #endif

    private func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}
#endif
