import EditRunKit
import SwiftUI

/// Settings → Custom Server: one server of the user's own (Ollama, LM Studio, vLLM, LiteLLM, a proxy). Dirty, valid
/// and visible-error rules live in `CustomServerFormState`.
struct CustomServerView: View {
    let providers: ProvidersSettingsModel

    @State private var form: CustomServerFormState
    /// The server's model IDs once loaded; nil before, or when it has no list (the ID is typed instead).
    @State private var listedModels: [String]?
    @State private var isLoadingModels = false
    @State private var isConfirmingRemove = false
    @State private var isConfirmingDiscard = false
    @State private var didSave = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    /// `preset` (screenshot scenes) opens the form with that draft typed, and its field errors shown.
    init(providers: ProvidersSettingsModel, preset: CustomEndpointDraft? = nil) {
        self.providers = providers
        _form = State(initialValue: preset.map { CustomServerFormState(preset: $0) } ?? CustomServerFormState(saved: providers.custom))
    }

    var body: some View {
        Form {
            serverSection
            modelSection
            advancedSection
            if providers.custom != nil {
                Section { Button("Remove Server", role: .destructive) { isConfirmingRemove = true } }
            }
        }
        .settingsAccessibilityLayout()
        .navigationTitle("Custom Server")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(form.asksToDiscard)
        .interactiveDismissDisabled(form.asksToDiscard)
        .toolbar {
            if form.asksToDiscard {
                ToolbarItem(placement: .topBarLeading) {
                    Button { isConfirmingDiscard = true } label: { Label("Back", systemImage: "chevron.backward") }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).fontWeight(.semibold).disabled(!form.canSave)
            }
        }
        .sensoryFeedback(.success, trigger: didSave)
        .confirmationDialog("Discard changes?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .confirmationDialog("Remove Server", isPresented: $isConfirmingRemove, titleVisibility: .visible) {
            Button("Remove Server", role: .destructive) { Task { await providers.removeCustom(); dismiss() } }
        } message: {
            Text("Its key is deleted too. Chats on its model will ask you to set it up again.")
        }
    }

    // MARK: Bindings

    private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<CustomEndpointDraft, Value>,
                                           _ field: CustomEndpointDraft.Field? = nil) -> Binding<Value> {
        Binding(get: { form.draft[keyPath: keyPath] }, set: { form.set(keyPath, to: $0, touching: field) })
    }

    private var trailing: TextAlignment { typeSize.isAccessibilitySize ? .leading : .trailing }

    // MARK: Server

    private var serverSection: some View {
        Section("Server") {
            LabeledContent("Name") {
                TextField("Name", text: binding(\.name, .name), prompt: Text("Custom")).multilineTextAlignment(trailing)
            }
            formatPicker
            VStack(alignment: .leading, spacing: 6) {
                Text("Server address")
                // Wraps rather than truncating, so a long URL stays readable at large text sizes.
                TextField("Server address", text: binding(\.url, .url), prompt: Text("http://192.168.1.20:11434/v1"), axis: .vertical)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.secondary)
                fieldError(.url)
                // The error already says what to fix; the guidance returns once the address is valid.
                if form.visibleErrors[.url] == nil {
                    Text("Use https, or plain http for this device or your local network. OpenAI format: the URL ends in its version, like …/v1. Claude format: the server's root.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("API key (optional)")
                SecureField("API key", text: binding(\.key, .key), prompt: Text("Paste key"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                fieldError(.key)
                Text(keyNote).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var keyNote: String {
        let base = "Kept in the Keychain and sent only to this server."
        guard let saved = providers.custom else { return base }
        if providers.keepsSavedKey(for: form.draft) { return base + " Leave blank to keep the saved key." }
        // The URL now points elsewhere: the saved key stays with its own server.
        return "The saved key is only sent to \(saved.baseURL.host ?? "the saved server"). Enter this server's key, or leave blank to send none. Saving removes the old key."
    }

    /// A menu beside its label; at accessibility sizes the choices are listed as rows, since the menu's value would clip.
    @ViewBuilder private var formatPicker: some View {
        let picker = Picker("Format", selection: binding(\.format)) {
            ForEach(WireFormat.allCases, id: \.self) { Text($0.shortName).tag($0) }
        }
        if typeSize.isAccessibilitySize {
            picker.pickerStyle(.inline)
        } else {
            picker.pickerStyle(.menu)
        }
    }

    // MARK: Model

    private var modelSection: some View {
        Section("Model") {
            if let listedModels, !listedModels.isEmpty {
                Picker("Model", selection: binding(\.modelID, .modelID)) {
                    if !listedModels.contains(form.draft.modelID) { Text("Choose…").tag(form.draft.modelID) }
                    ForEach(listedModels, id: \.self) { Text($0).tag($0) }
                }
            } else {
                TextField("Model ID", text: binding(\.modelID, .modelID), prompt: Text("llama3.1:8b"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            fieldError(.modelID)
            Button(action: loadModels) {
                if isLoadingModels {
                    HStack(spacing: 8) { ProgressView(); Text("Loading…") }
                } else {
                    Text("Load Models")
                }
            }
            .disabled(isLoadingModels || form.draft.url.trimmingCharacters(in: .whitespaces).isEmpty)
            if listedModels == [] || providers.customStatus.isFailure {
                Text("The server didn't list its models. Type the model's ID.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Advanced

    private var advancedSection: some View {
        Section {
            numberRow("Context window", \.contextWindow, .contextWindow, prompt: "128000", keyboard: .numberPad)
            numberRow("Input price", \.inputPrice, .inputPrice, prompt: "$ / 1M tokens", keyboard: .decimalPad)
            numberRow("Output price", \.outputPrice, .outputPrice, prompt: "$ / 1M tokens", keyboard: .decimalPad)
            Toggle("Accepts images", isOn: binding(\.supportsImages))
        } header: {
            Text("Advanced")
        } footer: {
            Text("Optional. These only affect cost tracking and image attachments.")
        }
    }

    @ViewBuilder private func numberRow(_ title: String, _ keyPath: WritableKeyPath<CustomEndpointDraft, String>,
                                        _ field: CustomEndpointDraft.Field, prompt: String, keyboard: UIKeyboardType) -> some View {
        LabeledContent(title) {
            TextField(title, text: binding(keyPath, field), prompt: Text(prompt))
                .keyboardType(keyboard)
                .multilineTextAlignment(trailing)
        }
        fieldError(field)
    }

    @ViewBuilder private func fieldError(_ field: CustomEndpointDraft.Field) -> some View {
        if let message = form.visibleErrors[field] {
            Label { Text(message) } icon: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red) }
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)  // wraps in full instead of truncating
        }
    }

    // MARK: Actions

    private func save() {
        let errors = providers.saveCustom(form.draft)
        guard errors.isEmpty, let saved = providers.custom else {
            form.record(serverErrors: errors)
            return
        }
        form.markSaved(saved)
        didSave.toggle()
        dismiss()
    }

    private func loadModels() {
        if case .failure(let rejection) = EndpointURLValidator.validate(form.draft.url) {
            form.record(serverErrors: [.url: rejection.message])
            return
        }
        isLoadingModels = true
        let snapshot = form.draft
        Task {
            listedModels = await providers.listCustomModels(snapshot) ?? []
            if form.draft.modelID.isEmpty, let first = listedModels?.first { form.set(\.modelID, to: first, touching: .modelID) }
            isLoadingModels = false
        }
    }
}

private extension WireFormat {
    /// The menu's choices: "OpenAI" or "Claude", as the spec words them.
    var shortName: String { self == .openAIChat ? "OpenAI" : "Claude" }
}

private extension ProvidersSettingsModel.Status {
    var isFailure: Bool {
        switch self {
        case .failed, .invalid: true
        default: false
        }
    }
}
