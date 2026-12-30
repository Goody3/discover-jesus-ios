#if DEBUG && os(iOS)
import AuthenticationServices

enum PlatformRegistrationRequestError: LocalizedError {
    case unsupportedOptions

    var errorDescription: String? {
        "The registration options are not supported for this app."
    }
}

enum PlatformRegistrationRequest {
    static func make(from options: RegistrationOptions) throws -> ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest {
        guard options.relyingPartyID == "onebreathpeople.com", options.supportsPlatformRequest else {
            throw PlatformRegistrationRequestError.unsupportedOptions
        }
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: options.relyingPartyID)
        let request = provider.createCredentialRegistrationRequest(
            challenge: options.challenge, name: options.userName, userID: options.userID
        )
        request.displayName = options.displayName
        request.userVerificationPreference = .required
        request.attestationPreference = .none
        return request
    }
}
#endif
