import Foundation

#if DEBUG
enum RegistrationCompletionError: LocalizedError {
    case invalidCredential
    case unconfirmed(status: Int?)

    var errorDescription: String? {
        switch self {
        case .invalidCredential:
            return "The passkey response is incomplete."
        case .unconfirmed(let status):
            if status == 409 {
                return "Registration could not be confirmed. The details may match an existing account; a passkey may already have been created."
            }
            if let status {
                return "Registration could not be confirmed (status \(status))."
            } else {
                return "Registration could not be confirmed."
            }
        }
    }
}

struct PendingRegistrationCompletion {
    fileprivate let body: Data

    init(challengeId: UUID, continuation: String, credentialId: Data, clientDataJSON: Data, attestationObject: Data) throws {
        guard challengeId != UUID(uuidString: "00000000-0000-0000-0000-000000000000"),
              !continuation.isEmpty, continuation.utf16.count <= 16_384,
              !credentialId.isEmpty, !clientDataJSON.isEmpty, !attestationObject.isEmpty else {
            throw RegistrationCompletionError.invalidCredential
        }
        let id = credentialId.base64URL
        body = try JSONEncoder().encode(Request(
            challengeId: challengeId,
            continuation: continuation,
            credential: Credential(
                id: id,
                rawId: id,
                type: "public-key",
                response: Response(
                    attestationObject: attestationObject.base64URL,
                    clientDataJSON: clientDataJSON.base64URL,
                    transports: []
                ),
                clientExtensionResults: Extensions()
            )
        ))
    }

    private struct Request: Encodable {
        let challengeId: UUID
        let continuation: String
        let credential: Credential
    }

    private struct Credential: Encodable {
        let id: String
        let rawId: String
        let type: String
        let response: Response
        let clientExtensionResults: Extensions
    }

    private struct Response: Encodable {
        let attestationObject: String
        let clientDataJSON: String
        let transports: [String]
    }

    private struct Extensions: Encodable {}
}

struct RegistrationCompletionClient {
    private let dataProvider: (URLRequest) async throws -> (Data, URLResponse)
    private let endpoint = URL(string: "https://api-dev.onebreathpeople.com/api/registration/passkey")!

    init() {
        dataProvider = RegistrationLocalTransport.send
    }

    init(dataProvider: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.dataProvider = dataProvider
    }

    func complete(_ pending: PendingRegistrationCompletion) async throws -> UUID {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = pending.body
        let (data, response) = try await dataProvider(request)
        guard let response = response as? HTTPURLResponse else {
            throw RegistrationCompletionError.unconfirmed(status: nil)
        }
        guard response.statusCode == 200 else {
            throw RegistrationCompletionError.unconfirmed(status: response.statusCode)
        }
        do {
            let result = try JSONDecoder().decode(CompletionResponse.self, from: data)
            guard result.accountId != UUID(uuidString: "00000000-0000-0000-0000-000000000000") else {
                throw RegistrationCompletionError.unconfirmed(status: nil)
            }
            return result.accountId
        } catch is DecodingError {
            throw RegistrationCompletionError.unconfirmed(status: nil)
        }
    }

    private struct CompletionResponse: Decodable {
        let accountId: UUID
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
#endif
