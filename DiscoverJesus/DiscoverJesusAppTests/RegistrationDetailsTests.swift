import XCTest
@testable import DiscoverJesus

#if DEBUG && os(iOS)
@MainActor
final class RegistrationInterruptionTests: XCTestCase {
    private let options = RegistrationOptions(
        challengeId: UUID(), continuation: "opaque", relyingPartyID: "onebreathpeople.com",
        userName: "Alex", displayName: "Alex", userID: Data([1]),
        challenge: Data(repeating: 1, count: 16), supportsPlatformRequest: true
    )
    private let passkey = CreatedRegistrationPasskey(
        credentialID: Data([1]), clientDataJSON: Data([2]), attestationObject: Data([3])
    )

    func testLeavingDuringOptionsIgnoresLateResponse() async throws {
        var continuation: CheckedContinuation<RegistrationStartResult, Error>?
        var creations = 0
        let model = RegistrationViewModel(
            start: { _ in try await withCheckedThrowingContinuation { continuation = $0 } },
            createPasskey: { _ in
                creations += 1; return self.passkey
            },
            complete: { _ in UUID() }
        )
        model.preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "5550100")
        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if continuation != nil { break }
            await Task.yield()
        }
        let request = try XCTUnwrap(continuation)
        model.screenDisappeared()
        request.resume(returning: .ready(options))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.preview.stage, .editing)
        XCTAssertEqual(creations, 0)
    }

    func testRepeatedOptionsRequestsAndLateCancelledResponseDoNotStartPasskey() async throws {
        var requests: [CheckedContinuation<RegistrationStartResult, Error>] = []
        var creations = 0
        let model = RegistrationViewModel(
            start: { _ in try await withCheckedThrowingContinuation { requests.append($0) } },
            createPasskey: { _ in
                creations += 1
                return self.passkey
            },
            complete: { _ in UUID() }
        )
        model.preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "5550100")
        model.preview.submit()
        model.startRegistration()
        model.startRegistration()
        for _ in 0..<1000 {
            if !requests.isEmpty { break }
            await Task.yield()
        }
        XCTAssertEqual(requests.count, 1)

        model.screenDisappeared()
        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if requests.count >= 2 { break }
            await Task.yield()
        }
        let first = try XCTUnwrap(requests.first)
        first.resume(returning: .ready(options))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.preview.stage, .checking)
        XCTAssertEqual(creations, 0)

        model.startRegistration()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(requests.count, 2)
        for request in requests.dropFirst() {
            request.resume(returning: .duplicate)
        }
        for _ in 0..<1000 {
            if model.preview.stage == .duplicateWarning { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .duplicateWarning)

        model.startRegistration()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(requests.count, 2)

        model.preview.editDetails()
        model.preview.details.name = "Another Name"
        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if requests.count >= 3 { break }
            await Task.yield()
        }
        XCTAssertEqual(requests.count, 3)
        if requests.count == 3 {
            requests[2].resume(throwing: RegistrationStartError.unavailable)
        }
        for _ in 0..<1000 {
            if model.preview.stage == .failed { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .failed)

        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if requests.count >= 4 { break }
            await Task.yield()
        }
        XCTAssertEqual(requests.count, 4)
        if requests.count == 4 {
            requests[3].resume(returning: .duplicate)
        }
        for _ in 0..<1000 {
            if model.preview.stage == .duplicateWarning { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .duplicateWarning)
    }

    func testLeavingDuringPasskeyKeepsUncertainCompletionForRetry() async throws {
        var creation: CheckedContinuation<CreatedRegistrationPasskey, Error>?
        var completion: CheckedContinuation<UUID, Error>?
        var creations = 0
        var submissions = 0
        let accountID = UUID()
        let model = RegistrationViewModel(
            start: { _ in .ready(self.options) },
            createPasskey: { _ in
                creations += 1
                return try await withCheckedThrowingContinuation { creation = $0 }
            },
            complete: { _ in
                submissions += 1
                if submissions == 1 {
                    return try await withCheckedThrowingContinuation { completion = $0 }
                }
                return accountID
            }
        )
        model.preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "5550100")
        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if creation != nil { break }
            await Task.yield()
        }
        let request = try XCTUnwrap(creation)
        model.screenDisappeared()
        XCTAssertFalse(model.preview.canEditDetails)
        request.resume(returning: passkey)
        for _ in 0..<1000 {
            if completion != nil { break }
            await Task.yield()
        }
        let submission = try XCTUnwrap(completion)
        model.screenDisappeared()
        submission.resume(throwing: URLError(.timedOut))
        for _ in 0..<1000 {
            if model.preview.stage == .retryAvailable { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .retryAvailable)
        model.retryCeremony()
        for _ in 0..<1000 {
            if model.preview.stage == .completed(accountID) { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .completed(accountID))
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(submissions, 2)
        model.startOver()
        XCTAssertEqual(model.preview.stage, .editing)
    }

    func testUnexpectedSystemErrorRequiresExplicitStartOver() async throws {
        var creations = 0
        var submissions = 0
        let model = RegistrationViewModel(
            start: { _ in .ready(self.options) },
            createPasskey: { _ in
                creations += 1
                throw PlatformPasskeyRegistrationError.systemFailure(
                    underlying: NSError(domain: "RegistrationTest", code: 23)
                )
            },
            complete: { _ in submissions += 1; return UUID() }
        )
        model.preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "5550100")
        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if model.preview.stage == .needsHelp { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .needsHelp)
        XCTAssertFalse(model.preview.canEditDetails)
        XCTAssertEqual(model.preview.needsHelpErrorMessage, "The system reported an unexpected passkey error.")
        model.preview.submit()
        model.startRegistration()
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(submissions, 0)

        model.startOver()
        XCTAssertEqual(model.preview.stage, .editing)
        XCTAssertTrue(model.preview.canEditDetails)
        XCTAssertNil(model.preview.needsHelpErrorMessage)
        XCTAssertNil(model.preview.errorMessage)
    }

    func testCancelledPasskeyCanBeTriedAgainWithClearMessage() async throws {
        var starts = 0
        let model = RegistrationViewModel(
            start: { _ in
                starts += 1
                return starts == 1 ? .ready(self.options) : .duplicate
            },
            createPasskey: { _ in throw PlatformPasskeyRegistrationError.cancelled },
            complete: { _ in XCTFail("Must not submit"); return UUID() }
        )
        model.preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "5550100")
        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if model.preview.stage == .failed { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .failed)
        XCTAssertTrue(model.preview.canEditDetails)
        XCTAssertEqual(model.preview.displayedErrorMessage, "Passkey creation was cancelled. You can try again.")

        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if model.preview.stage == .duplicateWarning { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.stage, .duplicateWarning)
        XCTAssertEqual(starts, 2)
    }

    func testRetryShowsFailureAndClearsItWhenRetryStartsOrIsDiscarded() async throws {
        var retry: CheckedContinuation<UUID, Error>?
        var submissions = 0
        let model = RegistrationViewModel(
            start: { _ in .ready(self.options) },
            createPasskey: { _ in self.passkey },
            complete: { _ in
                submissions += 1
                if submissions == 1 { throw RegistrationCompletionError.unconfirmed(status: 401) }
                return try await withCheckedThrowingContinuation { retry = $0 }
            }
        )
        model.preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "5550100")
        model.preview.submit()
        model.startRegistration()
        for _ in 0..<1000 {
            if model.preview.stage == .retryAvailable { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.retryErrorMessage, "Registration could not be confirmed (status 401).")

        model.retryCeremony()
        XCTAssertNil(model.preview.retryErrorMessage)
        XCTAssertNil(model.preview.errorMessage)
        for _ in 0..<1000 {
            if retry != nil { break }
            await Task.yield()
        }
        let pendingRetry = try XCTUnwrap(retry)
        pendingRetry.resume(throwing: RegistrationCompletionError.unconfirmed(status: 429))
        for _ in 0..<1000 {
            if model.preview.stage == .retryAvailable { break }
            await Task.yield()
        }
        XCTAssertEqual(model.preview.retryErrorMessage, "Registration could not be confirmed (status 429).")
        model.startOver()
        XCTAssertEqual(model.preview.stage, .editing)
        XCTAssertNil(model.preview.errorMessage)
    }
}
#endif

final class RegistrationDetailsTests: XCTestCase {
    func testMissingFieldsIncludeEmptyAndWhitespaceOnlyValues() {
        let details = RegistrationDetails(name: "  \n", email: "", mobile: "\t")

        XCTAssertEqual(details.missingFields, ["Name", "Email", "Mobile number"])
    }

    func testOnlyMissingFieldsAreReported() {
        let details = RegistrationDetails(name: "Alex", email: "  ", mobile: "+1 555 0100")

        XCTAssertEqual(details.missingFields, ["Email"])
    }

    func testAllProvidedDetailsAllowContinuing() {
        let details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "+1 555 0100")

        XCTAssertTrue(details.missingFields.isEmpty)
    }

    #if DEBUG
    private var readyOptions: RegistrationOptions {
        RegistrationOptions(
            challengeId: UUID(), continuation: "opaque", relyingPartyID: "onebreathpeople.com",
            userName: "Alex", displayName: "Alex", userID: Data([1]), challenge: Data(repeating: 1, count: 16),
            supportsPlatformRequest: true
        )
    }

    func testPreviewRequiresAllFieldsBeforeSimulatedDuplicateWarning() {
        var preview = RegistrationPreview()
        preview.simulateDuplicate = true

        preview.submit()

        XCTAssertEqual(preview.stage, .missingFields)
    }

    func testPreviewDuplicateCanBeEdited() {
        var preview = RegistrationPreview()
        preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "+1 555 0100")
        preview.simulateDuplicate = true

        preview.submit()
        XCTAssertEqual(preview.stage, .duplicateWarning)
        preview.editDetails()
        XCTAssertEqual(preview.stage, .editing)
        XCTAssertEqual(preview.details.name, "Alex")

    }

    func testPreviewReadyStartsNativePasskeyCreation() {
        var preview = RegistrationPreview()
        preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "+1 555 0100")

        preview.submit()
        XCTAssertEqual(preview.stage, .checking)
        let options = readyOptions
        preview.receiveStartResult(.ready(options))

        XCTAssertEqual(preview.stage, .creatingPasskey)
        XCTAssertEqual(preview.pendingOptions?.challengeId, options.challengeId)
    }

    func testRealDuplicateCanBeEdited() {
        var preview = RegistrationPreview()
        preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "+1 555 0100")
        preview.submit()

        preview.receiveStartResult(.duplicate)
        XCTAssertEqual(preview.stage, .duplicateWarning)
        preview.editDetails()
        XCTAssertEqual(preview.stage, .editing)
        XCTAssertEqual(preview.details.name, "Alex")
    }

    func testFailedOrCancelledCheckNeverContinuesAsNoDuplicate() {
        var preview = RegistrationPreview()
        preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "+1 555 0100")
        preview.submit()
        preview.fail("Check failed")
        XCTAssertEqual(preview.stage, .failed)
        XCTAssertEqual(preview.displayedErrorMessage, "Check failed")

        preview.submit()
        XCTAssertNil(preview.displayedErrorMessage)
        preview.editDetails()
        preview.receiveStartResult(.ready(readyOptions))
        XCTAssertEqual(preview.stage, .editing)
    }

    func testErrorDisappearsWhenEditingAfterFailedCheck() {
        var preview = RegistrationPreview()
        preview.details = RegistrationDetails(name: "Alex", email: "alex@example.com", mobile: "+1 555 0100")
        preview.submit()
        preview.fail("Check failed")

        preview.editDetails()

        XCTAssertNil(preview.displayedErrorMessage)
    }
    #endif
}
