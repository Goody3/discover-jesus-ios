import XCTest
@testable import DiscoverJesus

#if DEBUG
@MainActor
final class RegistrationCeremonyTests: XCTestCase {
    private let options = RegistrationOptions(
        challengeId: UUID(uuidString: "c6df3280-692c-49dd-a80c-b6f72763f38a")!,
        continuation: "opaque", relyingPartyID: "onebreathpeople.com",
        userName: "Alex", displayName: "Alex", userID: Data([1]),
        challenge: Data(repeating: 1, count: 16), supportsPlatformRequest: true
    )
    private let passkey = CreatedRegistrationPasskey(
        credentialID: Data([1, 2]), clientDataJSON: Data([3, 4]), attestationObject: Data([5, 6])
    )
    private let accountID = UUID(uuidString: "08ed536e-b9bc-4ac7-abaa-67da8c5a5376")!

    func testLostResponseRetriesTheSamePasskeyWithoutStartingAgain() async throws {
        var creations = 0
        var bodies: [Data] = []
        let client = RegistrationCompletionClient { request in
            bodies.append(try XCTUnwrap(request.httpBody))
            if bodies.count == 1 { throw URLError(.timedOut) }
            return (Data("{\"accountId\":\"\(self.accountID)\"}".utf8), self.response(200))
        }
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in creations += 1; return self.passkey },
            completeRegistration: { try await client.complete($0) }
        )

        do {
            try await ceremony.begin(with: options)
            XCTFail("A lost completion response must not be reported as success")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        XCTAssertEqual(ceremony.stage, .retryAvailable)
        do {
            try await ceremony.begin(with: options)
            XCTFail("An uncertain outcome must not create another passkey")
        } catch is RegistrationCeremonyError {}
        XCTAssertEqual(creations, 1)

        try await ceremony.retry()
        XCTAssertEqual(ceremony.stage, .completed(accountID))
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(bodies[0], bodies[1])
        do {
            try await ceremony.retry()
            XCTFail("A confirmed registration must not be submitted again")
        } catch is RegistrationCeremonyError {}
    }

    func testRepeatedRejectionDoesNotPermitNewPasskeyOrClaimFailureWasReconciled() async throws {
        var creations = 0
        let client = RegistrationCompletionClient { _ in (Data(), self.response(401)) }
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in creations += 1; return self.passkey },
            completeRegistration: { try await client.complete($0) }
        )
        for attempt in 0...1 {
            do {
                if attempt == 0 { try await ceremony.begin(with: options) }
                else { try await ceremony.retry() }
                XCTFail("An unauthorized response does not resolve an earlier uncertain outcome")
            } catch let error as RegistrationCompletionError {
                guard case .unconfirmed(status: 401) = error else {
                    return XCTFail("Expected unconfirmed status")
                }
            }
            XCTAssertEqual(ceremony.stage, .retryAvailable)
        }
        do {
            try await ceremony.begin(with: options)
            XCTFail("An unresolved attempt must not start another ceremony")
        } catch is RegistrationCeremonyError {}
        XCTAssertEqual(creations, 1)
    }

    func testIncompleteCreatedPasskeyRequiresHelpAndIsNotSubmitted() async throws {
        var submissions = 0
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in
                CreatedRegistrationPasskey(credentialID: Data([1]), clientDataJSON: Data([2]), attestationObject: nil)
            },
            completeRegistration: { _ in submissions += 1; return self.accountID }
        )
        do {
            try await ceremony.begin(with: options)
            XCTFail("An incomplete passkey response cannot complete registration")
        } catch is RegistrationCompletionError {}
        XCTAssertEqual(ceremony.stage, .needsHelp)
        XCTAssertEqual(submissions, 0)
        do {
            try await ceremony.begin(with: options)
            XCTFail("A created passkey with an unusable response must not be recreated automatically")
        } catch is RegistrationCeremonyError {}
    }

    func testPasskeyErrorIsSurfacedWithoutSubmitting() async throws {
        var submissions = 0
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in throw URLError(.cancelled) },
            completeRegistration: { _ in submissions += 1; return self.accountID }
        )
        do {
            try await ceremony.begin(with: options)
            XCTFail("A passkey error must be reported")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        }
        XCTAssertEqual(ceremony.stage, .passkeyFailed)
        XCTAssertEqual(submissions, 0)
    }

    #if os(iOS)
    func testUnexpectedSystemCredentialRequiresHelp() async throws {
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in throw PlatformPasskeyRegistrationError.unexpectedCredential },
            completeRegistration: { _ in XCTFail("Must not submit"); return self.accountID }
        )
        do {
            try await ceremony.begin(with: options)
            XCTFail("An unexpected credential must be reported")
        } catch PlatformPasskeyRegistrationError.unexpectedCredential {}
        XCTAssertEqual(ceremony.stage, .needsHelp)
    }

    func testUnexpectedSystemErrorRequiresAttentionWithoutSubmitting() async throws {
        let underlying = NSError(domain: "RegistrationTest", code: 23)
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in throw PlatformPasskeyRegistrationError.systemFailure(underlying: underlying) },
            completeRegistration: { _ in XCTFail("Must not submit"); return self.accountID }
        )
        do {
            try await ceremony.begin(with: options)
            XCTFail("An unexpected system error must be reported")
        } catch PlatformPasskeyRegistrationError.systemFailure {}
        XCTAssertEqual(ceremony.stage, .needsHelp)
    }

    func testAppleCancellationAndPreflightFailureRemainRetryable() async {
        let errors: [Error] = [
            PlatformPasskeyRegistrationError.cancelled,
            PlatformRegistrationRequestError.unsupportedOptions
        ]
        for error in errors {
            let ceremony = RegistrationCeremony(
                createPasskey: { _ in throw error },
                completeRegistration: { _ in XCTFail("Must not submit"); return self.accountID }
            )
            do {
                try await ceremony.begin(with: options)
                XCTFail("The passkey error must be reported")
            } catch {
                XCTAssertEqual(ceremony.stage, .passkeyFailed)
            }
        }
    }
    #endif

    func testCancelledCompletionKeepsTheOriginalAttemptForRetry() async throws {
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in self.passkey },
            completeRegistration: { _ in throw URLError(.cancelled) }
        )
        do {
            try await ceremony.begin(with: options)
            XCTFail("A cancelled completion must not be reported as success")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        }
        XCTAssertEqual(ceremony.stage, .retryAvailable)
    }

    func testConcurrentRetriesDoNotSubmitTwice() async throws {
        var submissions = 0
        var retryContinuation: CheckedContinuation<UUID, Error>?
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in self.passkey },
            completeRegistration: { _ in
                submissions += 1
                if submissions == 1 { throw URLError(.timedOut) }
                return try await withCheckedThrowingContinuation { retryContinuation = $0 }
            }
        )
        do {
            try await ceremony.begin(with: options)
            XCTFail("Expected the first response to be lost")
        } catch is URLError {}
        let retry = Task { try await ceremony.retry() }
        for _ in 0..<1000 {
            if retryContinuation != nil { break }
            await Task.yield()
        }
        guard let retryContinuation else {
            retry.cancel()
            return XCTFail("The retry did not start")
        }
        XCTAssertEqual(ceremony.stage, .submitting)
        do {
            try await ceremony.retry()
            XCTFail("A retry must not run while another submission is in progress")
        } catch is RegistrationCeremonyError {}
        retryContinuation.resume(returning: accountID)
        try await retry.value
        XCTAssertEqual(submissions, 2)
        XCTAssertEqual(ceremony.stage, .completed(accountID))
    }

    func testConcurrentBeginCannotCreateAnotherPasskey() async throws {
        var creationContinuation: CheckedContinuation<CreatedRegistrationPasskey, Error>?
        var creations = 0
        let ceremony = RegistrationCeremony(
            createPasskey: { _ in
                creations += 1
                return try await withCheckedThrowingContinuation { creationContinuation = $0 }
            },
            completeRegistration: { _ in self.accountID }
        )
        let first = Task { try await ceremony.begin(with: options) }
        for _ in 0..<1000 {
            if creationContinuation != nil { break }
            await Task.yield()
        }
        guard let creationContinuation else {
            first.cancel()
            return XCTFail("The first passkey request did not start")
        }
        XCTAssertEqual(ceremony.stage, .creatingPasskey)
        do {
            try await ceremony.begin(with: options)
            XCTFail("A second passkey request must not run while one is in progress")
        } catch is RegistrationCeremonyError {}
        creationContinuation.resume(returning: passkey)
        try await first.value
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(ceremony.stage, .completed(accountID))
    }

    private func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: URL(string: "https://api-dev.onebreathpeople.com/api/registration/passkey")!,
            statusCode: status, httpVersion: nil, headerFields: nil
        )!
    }
}
#endif
