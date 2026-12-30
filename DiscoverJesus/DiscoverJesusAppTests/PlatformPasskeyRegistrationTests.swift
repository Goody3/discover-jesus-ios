import XCTest
#if DEBUG && os(iOS)
import AuthenticationServices
import UIKit
@testable import DiscoverJesus

@MainActor
final class PlatformPasskeyRegistrationTests: XCTestCase {
    func testCancellationWaitsForSystemCallbackAndPreventsAnotherRequest() async throws {
        let options = RegistrationOptions(
            challengeId: UUID(), continuation: "opaque", relyingPartyID: "onebreathpeople.com",
            userName: "Alex", displayName: "Alex", userID: Data([1]),
            challenge: Data(repeating: 1, count: 16), supportsPlatformRequest: true
        )
        let anchor = try window()
        var startedController: ASAuthorizationController?
        let registrar = PlatformPasskeyRegistration(anchor: anchor) { startedController = $0 }
        let first = Task { try await registrar.create(options) }
        for _ in 0..<1000 {
            if startedController != nil { break }
            await Task.yield()
        }
        guard let controller = startedController else {
            first.cancel()
            return XCTFail("The platform request did not start")
        }
        XCTAssertTrue(registrar.presentationAnchor(for: controller) === anchor)
        first.cancel()
        do {
            _ = try await registrar.create(options)
            XCTFail("Cancellation must not permit another request before the system responds")
        } catch PlatformPasskeyRegistrationError.alreadyInProgress {}

        let systemError = NSError(domain: "RegistrationTest", code: ASAuthorizationError.Code.canceled.rawValue)
        registrar.authorizationController(controller: controller, didCompleteWithError: systemError)
        registrar.authorizationController(controller: controller, didCompleteWithError: systemError)
        do {
            _ = try await first.value
            XCTFail("The system error must reach the caller")
        } catch PlatformPasskeyRegistrationError.systemFailure(let underlying) {
            let error = underlying as NSError
            XCTAssertEqual(error.domain, systemError.domain)
            XCTAssertEqual(error.code, systemError.code)
        }
    }

    func testAppleCancellationIsReportedAsRetryable() async throws {
        let options = RegistrationOptions(
            challengeId: UUID(), continuation: "opaque", relyingPartyID: "onebreathpeople.com",
            userName: "Alex", displayName: "Alex", userID: Data([1]),
            challenge: Data(repeating: 1, count: 16), supportsPlatformRequest: true
        )
        var startedController: ASAuthorizationController?
        let registrar = PlatformPasskeyRegistration(anchor: try window()) { startedController = $0 }
        let attempt = Task { try await registrar.create(options) }
        for _ in 0..<1000 {
            if startedController != nil { break }
            await Task.yield()
        }
        let controller = try XCTUnwrap(startedController)
        let cancelled = NSError(domain: ASAuthorizationError.errorDomain, code: ASAuthorizationError.Code.canceled.rawValue)
        registrar.authorizationController(controller: controller, didCompleteWithError: cancelled)
        do {
            _ = try await attempt.value
            XCTFail("Cancellation must be reported")
        } catch PlatformPasskeyRegistrationError.cancelled {}
    }

    func testUnsupportedRelyingPartyNeverStartsSystemRequest() async throws {
        let options = RegistrationOptions(
            challengeId: UUID(), continuation: "opaque", relyingPartyID: "localhost",
            userName: "Alex", displayName: nil, userID: Data([1]),
            challenge: Data(repeating: 1, count: 16), supportsPlatformRequest: true
        )
        var didPerform = false
        let registrar = PlatformPasskeyRegistration(anchor: try window()) { _ in didPerform = true }
        do {
            _ = try await registrar.create(options)
            XCTFail("An unexpected relying party must be rejected")
        } catch is PlatformRegistrationRequestError {}
        XCTAssertFalse(didPerform)
    }

    private func window() throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene)
        return UIWindow(windowScene: scene)
    }
}
#endif
