import SwiftUI

/// Asks for a chosen .p12's password. The view keeps it only in state, cleared on success, cancel and dismiss; it is
/// then saved with the certificate in the Keychain. A wrong password or damaged file shows inline, and the sheet stays open to try again.
struct P12PasswordSheet: View {
    let fileName: String
    let onSubmit: (String) async -> String?

    @State private var password = ""
    @State private var error: String?
    @State private var isWorking = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(fileName: String, initialError: String? = nil, onSubmit: @escaping (String) async -> String?) {
        self.fileName = fileName
        self.onSubmit = onSubmit
        _error = State(initialValue: initialError)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .submitLabel(.go)
                        .onSubmit(submit)
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text(fileName).lineLimit(1).truncationMode(.middle)
                } footer: {
                    Text("Leave it empty if the file has no password. It's saved with the certificate in this device's Keychain.")
                }
            }
            .settingsAccessibilityLayout()
            .navigationTitle("Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isWorking) }
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking { ProgressView() } else { Button("Import", action: submit) }
                }
            }
            .interactiveDismissDisabled(isWorking)
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .onDisappear { password = "" }
    }

    private func submit() {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            error = await onSubmit(password)
            isWorking = false
            if error == nil { password = "" }
        }
    }
}
