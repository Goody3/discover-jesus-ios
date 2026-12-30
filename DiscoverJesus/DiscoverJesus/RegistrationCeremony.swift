import Foundation

#if DEBUG
struct CreatedRegistrationPasskey {
    let credentialID: Data
    let clientDataJSON: Data
    let attestationObject: Data?
}

enum RegistrationCeremonyError: LocalizedError {
    case invalidState

    var errorDescription: String? {
        "Registration cannot continue from its current state."
    }
}

@MainActor
final class RegistrationCeremony {
    enum Stage: Equatable {
        case ready
        case creatingPasskey
        case passkeyFailed
        case submitting
        case retryAvailable
        case needsHelp
        case completed(UUID)
    }

    private let createPasskey: (RegistrationOptions) async throws -> CreatedRegistrationPasskey
    private let completeRegistration: (PendingRegistrationCompletion) async throws -> UUID
    private var pending: PendingRegistrationCompletion?
    private(set) var stage: Stage = .ready

    init(
        createPasskey: @escaping (RegistrationOptions) async throws -> CreatedRegistrationPasskey,
        completeRegistration: @escaping (PendingRegistrationCompletion) async throws -> UUID
    ) {
        self.createPasskey = createPasskey
        self.completeRegistration = completeRegistration
    }

    func begin(with options: RegistrationOptions) async throws {
        guard stage == .ready else { throw RegistrationCeremonyError.invalidState }
        stage = .creatingPasskey

        let passkey: CreatedRegistrationPasskey
        do {
            passkey = try await createPasskey(options)
        } catch {
            #if os(iOS)
            if let platformError = error as? PlatformPasskeyRegistrationError {
                switch platformError {
                case .unexpectedCredential, .systemFailure:
                    stage = .needsHelp
                case .alreadyInProgress, .cancelled:
                    stage = .passkeyFailed
                }
            } else {
                stage = .passkeyFailed
            }
            #else
            stage = .passkeyFailed
            #endif
            throw error
        }

        do {
            guard let attestation = passkey.attestationObject else {
                throw RegistrationCompletionError.invalidCredential
            }
            pending = try PendingRegistrationCompletion(
                challengeId: options.challengeId, continuation: options.continuation,
                credentialId: passkey.credentialID, clientDataJSON: passkey.clientDataJSON,
                attestationObject: attestation
            )
        } catch {
            stage = .needsHelp
            throw error
        }
        try await submit()
    }

    func retry() async throws {
        guard stage == .retryAvailable, pending != nil else {
            throw RegistrationCeremonyError.invalidState
        }
        try await submit()
    }

    private func submit() async throws {
        guard let pending else { throw RegistrationCeremonyError.invalidState }
        stage = .submitting
        do {
            let accountID = try await completeRegistration(pending)
            self.pending = nil
            stage = .completed(accountID)
        } catch {
            stage = .retryAvailable
            throw error
        }
    }
}
#endif
