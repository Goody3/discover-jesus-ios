import Foundation

#if DEBUG
enum RegistrationStartError: LocalizedError {
    case invalidResponse
    case invalidDetails
    case rateLimited
    case unavailable
    case unexpectedStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The registration service returned an invalid response."
        case .invalidDetails:
            "Check your details and try again."
        case .rateLimited:
            "Too many registration attempts. Please wait and try again."
        case .unavailable:
            "Account registration is not available yet."
        case .unexpectedStatus(let status):
            "The registration request failed (status \(status))."
        }
    }
}

private final class RejectRegistrationRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum RegistrationLocalTransport {
    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = URLSession(
            configuration: .ephemeral,
            delegate: RejectRegistrationRedirects(),
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }
}

enum RegistrationStartResult {
    case duplicate
    case ready(RegistrationOptions)
}

struct RegistrationOptions {
    let challengeId: UUID
    let continuation: String
    let relyingPartyID: String
    let userName: String
    let displayName: String?
    let userID: Data
    let challenge: Data
    let supportsPlatformRequest: Bool
}

struct RegistrationStartClient {
    private let dataProvider: (URLRequest) async throws -> (Data, URLResponse)
    private let endpoint = URL(string: "https://api-dev.onebreathpeople.com/api/registration/passkey/options")!

    init() {
        self.dataProvider = RegistrationLocalTransport.send
    }

    init(dataProvider: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.dataProvider = dataProvider
    }

    func start(_ details: RegistrationDetails) async throws -> RegistrationStartResult {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(StartRequest(
            name: details.name, email: details.email, mobile: details.mobile, confirmDuplicate: false
        ))
        let (data, response) = try await dataProvider(request)
        guard let response = response as? HTTPURLResponse else {
            throw RegistrationStartError.invalidResponse
        }
        switch response.statusCode {
        case 200:
            do {
                let result = try JSONDecoder().decode(StartResponse.self, from: data)
                guard let options = result.registrationOptions else { throw RegistrationStartError.invalidResponse }
                return .ready(options)
            } catch is DecodingError {
                throw RegistrationStartError.invalidResponse
            }
        case 400:
            throw RegistrationStartError.invalidDetails
        case 409:
            return .duplicate
        case 429:
            throw RegistrationStartError.rateLimited
        case 503:
            throw RegistrationStartError.unavailable
        default:
            throw RegistrationStartError.unexpectedStatus(response.statusCode)
        }
    }

    private struct StartRequest: Encodable {
        let name: String
        let email: String
        let mobile: String
        let confirmDuplicate: Bool
    }

    private struct StartResponse: Decodable {
        let challengeId: UUID
        let continuation: String
        let options: Options

        var registrationOptions: RegistrationOptions? {
            guard challengeId != UUID(uuidString: "00000000-0000-0000-0000-000000000000"),
                  !continuation.isEmpty, continuation.utf16.count <= 16_384,
                  !options.rp.id.isEmpty,
                  !options.user.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let challenge = Self.base64URL(options.challenge, length: 16...1024),
                  let userID = Self.base64URL(options.user.id, length: 1...64),
                  options.authenticatorSelection.residentKey == "required",
                  options.authenticatorSelection.userVerification == "required" else {
                return nil
            }
            return RegistrationOptions(
                challengeId: challengeId, continuation: continuation, relyingPartyID: options.rp.id,
                userName: options.user.name, displayName: options.user.displayName,
                userID: userID, challenge: challenge,
                supportsPlatformRequest: options.attestation == "none"
                    && options.pubKeyCredParams?.contains(where: { $0.type == "public-key" && $0.alg == -7 }) == true
                    && (options.excludeCredentials?.isEmpty ?? true)
                    && (options.extensions?.isEmpty ?? true)
                    && (options.authenticatorSelection.authenticatorAttachment == nil
                        || options.authenticatorSelection.authenticatorAttachment == "platform")
            )
        }

        private static func base64URL(_ value: String, length: ClosedRange<Int>) -> Data? {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
            guard !value.isEmpty, value.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
            let base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let padded = base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
            guard let data = Data(base64Encoded: padded), length.contains(data.count) else { return nil }
            return data
        }

        struct Options: Decodable {
            let rp: RelyingParty
            let user: User
            let challenge: String
            let authenticatorSelection: Selection
            let attestation: String?
            let pubKeyCredParams: [Algorithm]?
            let excludeCredentials: [IgnoredObject]?
            let extensions: IgnoredObject?
        }

        struct RelyingParty: Decodable { let id: String }
        struct User: Decodable { let id: String; let name: String; let displayName: String? }
        struct Selection: Decodable {
            let residentKey: String
            let userVerification: String
            let authenticatorAttachment: String?
        }
        struct Algorithm: Decodable { let type: String; let alg: Int }
        struct IgnoredObject: Decodable {
            let isEmpty: Bool

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: AnyKey.self)
                isEmpty = container.allKeys.isEmpty
            }

            struct AnyKey: CodingKey {
                let stringValue: String
                let intValue: Int?
                init?(stringValue: String) { self.stringValue = stringValue; intValue = nil }
                init?(intValue: Int) { self.intValue = intValue; stringValue = String(intValue) }
            }
        }
    }
}
#endif
