#if DEBUG && os(iOS)
import AuthenticationServices

enum PlatformPasskeyRegistrationError: LocalizedError {
    case alreadyInProgress
    case cancelled
    case unexpectedCredential
    case systemFailure(underlying: Error)

    var errorDescription: String? {
        switch self {
        case .alreadyInProgress:
            "A passkey request is already in progress."
        case .cancelled:
            "Passkey creation was cancelled. You can try again."
        case .unexpectedCredential:
            "The passkey response could not be used. A passkey may have been created."
        case .systemFailure:
            "The system reported an unexpected passkey error."
        }
    }
}

@MainActor
final class PlatformPasskeyRegistration: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    private let perform: (ASAuthorizationController) -> Void
    private var activeController: ASAuthorizationController?
    private var continuation: CheckedContinuation<CreatedRegistrationPasskey, Error>?
    private var keepAlive: PlatformPasskeyRegistration?

    init(anchor: ASPresentationAnchor, perform: @escaping (ASAuthorizationController) -> Void = { $0.performRequests() }) {
        self.anchor = anchor
        self.perform = perform
    }

    func create(_ options: RegistrationOptions) async throws -> CreatedRegistrationPasskey {
        guard activeController == nil else { throw PlatformPasskeyRegistrationError.alreadyInProgress }
        let request = try PlatformRegistrationRequest.make(from: options)
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            activeController = controller
            keepAlive = self
            // Task cancellation must not discard a credential returned by the system.
            perform(controller)
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        anchor
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard controller === activeController else { return }
        guard let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration else {
            finish(.failure(PlatformPasskeyRegistrationError.unexpectedCredential))
            return
        }
        finish(.success(CreatedRegistrationPasskey(
            credentialID: credential.credentialID,
            clientDataJSON: credential.rawClientDataJSON,
            attestationObject: credential.rawAttestationObject
        )))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        guard controller === activeController else { return }
        let systemError = error as NSError
        if systemError.domain == ASAuthorizationError.errorDomain,
           systemError.code == ASAuthorizationError.Code.canceled.rawValue {
            finish(.failure(PlatformPasskeyRegistrationError.cancelled))
        } else {
            finish(.failure(PlatformPasskeyRegistrationError.systemFailure(underlying: error)))
        }
    }

    private func finish(_ result: Result<CreatedRegistrationPasskey, Error>) {
        let continuation = self.continuation
        self.continuation = nil
        activeController = nil
        keepAlive = nil
        continuation?.resume(with: result)
    }
}
#endif
