import XCTest
@testable import DiscoverJesus

#if DEBUG
final class RegistrationCompletionClientTests: XCTestCase {
    private let endpoint = URL(string: "https://api-dev.onebreathpeople.com/api/registration/passkey")!
    private let challengeId = UUID(uuidString: "c6df3280-692c-49dd-a80c-b6f72763f38a")!
    private let accountId = UUID(uuidString: "08ed536e-b9bc-4ac7-abaa-67da8c5a5376")!

    @MainActor
    func testCompletionUsesWebAuthnPayloadAndReturnsAccountId() async throws {
        let client = RegistrationCompletionClient { request in
            XCTAssertEqual(request.url, self.endpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual((json["challengeId"] as? String)?.lowercased(), self.challengeId.uuidString.lowercased())
            XCTAssertEqual(json["continuation"] as? String, "opaque")
            let credential = try XCTUnwrap(json["credential"] as? [String: Any])
            XCTAssertEqual(credential["id"] as? String, "-_8")
            XCTAssertEqual(credential["rawId"] as? String, "-_8")
            XCTAssertEqual(credential["type"] as? String, "public-key")
            XCTAssertEqual((credential["clientExtensionResults"] as? [String: Any])?.count, 0)
            let response = try XCTUnwrap(credential["response"] as? [String: Any])
            XCTAssertEqual(response["clientDataJSON"] as? String, "AQID")
            XCTAssertEqual(response["attestationObject"] as? String, "BAU")
            XCTAssertEqual(response["transports"] as? [String], [])
            return (Data("{\"accountId\":\"\(self.accountId)\"}".utf8), self.response(200))
        }

        let result = try await client.complete(pending())
        XCTAssertEqual(result, accountId)
    }

    @MainActor
    func testLostResponseCanRetryExactlyTheSamePayload() async throws {
        var bodies: [Data] = []
        let client = RegistrationCompletionClient { request in
            bodies.append(try XCTUnwrap(request.httpBody))
            if bodies.count == 1 {
                throw URLError(.timedOut)
            }
            return (Data("{\"accountId\":\"\(self.accountId)\"}".utf8), self.response(200))
        }
        let completion = try pending()

        do {
            _ = try await client.complete(completion)
            XCTFail("A lost response must not be reported as success")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        XCTAssertEqual(bodies.count, 1)
        let result = try await client.complete(completion)
        XCTAssertEqual(result, accountId)
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(bodies[0], bodies[1])
    }

    @MainActor
    func testFailureAndMalformedSuccessRemainUnconfirmed() async throws {
        for (status, body) in [
            (401, "{}"), (409, "{}"), (429, "{}"), (503, "{}"),
            (200, "{}"), (200, "{\"accountId\":\"00000000-0000-0000-0000-000000000000\"}")
        ] {
            let client = RegistrationCompletionClient { _ in
                (Data(body.utf8), self.response(status))
            }
            do {
                _ = try await client.complete(pending())
                XCTFail("An invalid or unsuccessful response must not confirm registration")
            } catch let error as RegistrationCompletionError {
                guard case .unconfirmed = error else {
                    return XCTFail("Expected unconfirmed outcome")
                }
            }
        }
    }

    func testIncompletePasskeyResponseCannotBePrepared() throws {
        XCTAssertThrowsError(try PendingRegistrationCompletion(
            challengeId: challengeId, continuation: "opaque", credentialId: Data(),
            clientDataJSON: Data([1]), attestationObject: Data([2])
        ))
        XCTAssertThrowsError(try PendingRegistrationCompletion(
            challengeId: challengeId, continuation: "", credentialId: Data([1]),
            clientDataJSON: Data([2]), attestationObject: Data([3])
        ))
    }

    func testConflictExplainsPossibleDuplicateWithoutClaimingOutcome() {
        let error = RegistrationCompletionError.unconfirmed(status: 409)
        XCTAssertEqual(
            error.localizedDescription,
            "Registration could not be confirmed. The details may match an existing account; a passkey may already have been created."
        )
    }

    private func pending() throws -> PendingRegistrationCompletion {
        try PendingRegistrationCompletion(
            challengeId: challengeId, continuation: "opaque",
            credentialId: Data([0xfb, 0xff]), clientDataJSON: Data([1, 2, 3]),
            attestationObject: Data([4, 5])
        )
    }

    private func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}
#endif
