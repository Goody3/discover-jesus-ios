import SwiftUI
import UIKit
import Combine

struct RegistrationDetails: Encodable {
    var name = ""
    var email = ""
    var mobile = ""

    var missingFields: [String] {
        [
            ("Name", name),
            ("Email", email),
            ("Mobile number", mobile)
        ]
        .compactMap { label, value in
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? label : nil
        }
    }
}

#if DEBUG
struct RegistrationPreview {
    nonisolated enum Stage: Equatable {
        case editing
        case missingFields
        case checking
        case duplicateWarning
        case creatingPasskey
        case retryAvailable
        case needsHelp
        case completed(UUID)
        case failed
    }

    var details = RegistrationDetails()
    var simulateDuplicate = false
    var errorMessage: String?
    var pendingOptions: RegistrationOptions?
    private(set) var stage: Stage = .editing

    var displayedErrorMessage: String? {
        stage == .failed ? errorMessage : nil
    }

    var retryErrorMessage: String? {
        stage == .retryAvailable ? errorMessage : nil
    }

    var needsHelpErrorMessage: String? {
        stage == .needsHelp ? errorMessage : nil
    }

    var canEditDetails: Bool {
        switch stage {
        case .editing, .missingFields, .failed:
            true
        default:
            false
        }
    }

    mutating func submit() {
        guard canEditDetails else { return }
        if !details.missingFields.isEmpty {
            stage = .missingFields
        } else {
            errorMessage = nil
            stage = simulateDuplicate ? .duplicateWarning : .checking
        }
    }

    mutating func receiveStartResult(_ result: RegistrationStartResult) {
        guard stage == .checking else { return }
        switch result {
        case .duplicate: stage = .duplicateWarning
        case .ready(let options):
            pendingOptions = options
            stage = .creatingPasskey
        }
    }

    mutating func fail(_ message: String) {
        guard stage == .checking else { return }
        errorMessage = message
        stage = .failed
    }

    mutating func receiveCeremonyStage(_ ceremonyStage: RegistrationCeremony.Stage) {
        switch ceremonyStage {
        case .ready:
            break
        case .creatingPasskey:
            stage = .creatingPasskey
        case .passkeyFailed:
            stage = .failed
        case .submitting:
            stage = .creatingPasskey
        case .retryAvailable:
            stage = .retryAvailable
        case .needsHelp:
            stage = .needsHelp
        case .completed(let accountID):
            stage = .completed(accountID)
        }
    }

    mutating func editDetails() {
        stage = .editing
    }

}
#endif

#if DEBUG && os(iOS)
@MainActor
final class RegistrationViewModel: ObservableObject {
    @Published var preview = RegistrationPreview()
    private var checkTask: Task<Void, Never>?
    private var ceremonyTask: Task<Void, Never>?
    private var ceremony: RegistrationCeremony?
    private let start: (RegistrationDetails) async throws -> RegistrationStartResult
    private let createPasskey: (RegistrationOptions) async throws -> CreatedRegistrationPasskey
    private let complete: (PendingRegistrationCompletion) async throws -> UUID

    init(
        start: @escaping (RegistrationDetails) async throws -> RegistrationStartResult,
        createPasskey: @escaping (RegistrationOptions) async throws -> CreatedRegistrationPasskey,
        complete: @escaping (PendingRegistrationCompletion) async throws -> UUID
    ) {
        self.start = start
        self.createPasskey = createPasskey
        self.complete = complete
    }

    convenience init() {
        let client = RegistrationStartClient()
        let completion = RegistrationCompletionClient()
        self.init(
            start: { try await client.start($0) },
            createPasskey: { options in
                guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
                      let anchor = scene.windows.first(where: { $0.isKeyWindow }) else {
                    throw RegistrationWindowError.unavailable
                }
                return try await PlatformPasskeyRegistration(anchor: anchor).create(options)
            },
            complete: { try await completion.complete($0) }
        )
    }

    func startRegistration() {
        guard preview.stage == .checking, checkTask == nil else { return }
        let details = preview.details
        checkTask = Task {
            do {
                let result = try await start(details)
                guard !Task.isCancelled else { return }
                checkTask = nil
                guard preview.stage == .checking else { return }
                preview.receiveStartResult(result)
                if case .ready(let options) = result {
                    beginCeremony(options)
                }
            } catch {
                guard !Task.isCancelled else { return }
                checkTask = nil
                let message = (error as? RegistrationStartError)?.localizedDescription
                    ?? "Unable to contact the development API. Please try again."
                preview.fail(message)
            }
        }
    }

    func screenDisappeared() {
        if preview.stage == .checking {
            checkTask?.cancel()
            checkTask = nil
            preview.editDetails()
        }
    }

    func startOver() {
        switch preview.stage {
        case .retryAvailable, .needsHelp, .completed:
            break
        default:
            return
        }
        ceremony = nil
        preview.pendingOptions = nil
        preview.errorMessage = nil
        preview.editDetails()
    }

    func retryCeremony() {
        guard let ceremony, preview.stage == .retryAvailable else { return }
        preview.errorMessage = nil
        preview.receiveCeremonyStage(.submitting)
        ceremonyTask = Task {
            do {
                try await ceremony.retry()
            } catch {
                preview.errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? "The completion retry could not be confirmed."
            }
            preview.receiveCeremonyStage(ceremony.stage)
        }
    }

    private func beginCeremony(_ options: RegistrationOptions) {
        let newCeremony = RegistrationCeremony(createPasskey: createPasskey, completeRegistration: complete)
        ceremony = newCeremony
        preview.pendingOptions = nil
        ceremonyTask = Task {
            do {
                try await newCeremony.begin(with: options)
            } catch {
                preview.errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? "The passkey flow could not be completed."
            }
            preview.receiveCeremonyStage(newCeremony.stage)
        }
    }
}

private enum RegistrationWindowError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "The registration window could not be prepared."
    }
}

struct RegistrationView: View {
    @ObservedObject var model: RegistrationViewModel
    @State private var showDiscardConfirmation = false

    var body: some View {
        Form {
            Section {
                Text("Debug preview. Continue sends your details to the local development API and, for compatible options, starts the native passkey flow.")
                    .foregroundStyle(.secondary)
            }

            Section("Your details") {
                TextField("Name", text: $model.preview.details.name)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)

                TextField("Email", text: $model.preview.details.email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("Mobile number", text: $model.preview.details.mobile)
                    .textContentType(.telephoneNumber)
                    .keyboardType(.phonePad)
            }
            .disabled(!model.preview.canEditDetails)

            if model.preview.stage == .missingFields && !model.preview.details.missingFields.isEmpty {
                Section {
                    Text("Enter: \(model.preview.details.missingFields.joined(separator: ", ")).")
                        .foregroundStyle(.red)
                }
            }

            Section("Preview controls") {
                Toggle("Simulate duplicate match", isOn: $model.preview.simulateDuplicate)
                Text("When enabled, no details are sent and the warning is simulated.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .disabled(!model.preview.canEditDetails)

            Section {
                Button("Continue") {
                    model.preview.submit()
                    if model.preview.stage == .checking {
                        model.startRegistration()
                    }
                }
                .disabled(!model.preview.canEditDetails)
                if model.preview.stage == .checking {
                    ProgressView("Starting registration...")
                }
                if model.preview.stage == .creatingPasskey {
                    ProgressView("Creating passkey...")
                }
            } footer: {
                Text("Native registration is debug-only. You can continue reading without an account.")
            }

            if model.preview.stage == .retryAvailable {
                Section("Registration outcome uncertain") {
                    Text("The passkey response could not be confirmed. Retry only the same completion; do not start another passkey.")
                    if let message = model.preview.retryErrorMessage {
                        Text(message)
                            .foregroundStyle(.red)
                    }
                    Button("Retry completion") {
                        model.retryCeremony()
                    }
                    Button("Start over", role: .destructive) {
                        showDiscardConfirmation = true
                    }
                }
            }

            if model.preview.stage == .needsHelp {
                Section("Passkey needs attention") {
                    Text("A passkey may have been created, but registration could not be completed. Starting over may create another passkey.")
                    if let message = model.preview.needsHelpErrorMessage {
                        Text(message)
                            .foregroundStyle(.red)
                    }
                    Button("Start over") {
                        model.startOver()
                    }
                }
            }

            if case .completed(let accountID) = model.preview.stage {
                Section("Registration complete") {
                    Text("Account \(accountID.uuidString) was confirmed.")
                    Button("Register another account") {
                        model.startOver()
                    }
                }
            }

            if let errorMessage = model.preview.displayedErrorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Create an account")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Discard pending registration?", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
            Button("Discard and start over", role: .destructive) {
                model.startOver()
            }
            Button("Keep pending registration", role: .cancel) {}
        } message: {
            Text("The account may already exist. Discarding prevents retrying this passkey response; you may need help resolving the outcome.")
        }
        .alert(
            "Possible duplicate account",
            isPresented: Binding(
                get: { model.preview.stage == .duplicateWarning },
                set: { if !$0 && model.preview.stage == .duplicateWarning { model.preview.editDetails() } }
            )
        ) {
            Button("Edit details", role: .cancel) {
                model.preview.editDetails()
            }
        } message: {
            Text(model.preview.simulateDuplicate
                ? "This is a simulated match. Change at least one detail to continue."
                : "An account with these details already exists. Change at least one detail to continue.")
        }
        .onDisappear {
            model.screenDisappeared()
        }
    }
}
#endif
