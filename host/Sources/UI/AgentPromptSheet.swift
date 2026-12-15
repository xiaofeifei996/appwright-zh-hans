import EditRunKit
import SwiftUI

/// "New with Agent": describe the app, pick the model, Start.
struct AgentPromptSheet: View {
    let settings: AgentSettingsModel
    let onStart: (String, [StagedAttachment]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var prompt: String
    @State private var attachments = AttachmentComposer()
    @FocusState private var isFocused: Bool
    @State private var isPickingModel = false

    init(settings: AgentSettingsModel, initialPrompt: String = "", onStart: @escaping (String, [StagedAttachment]) -> Void) {
        self.settings = settings
        self.onStart = onStart
        _prompt = State(initialValue: initialPrompt)
    }

    private var trimmed: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                TextField("Describe the app you want", text: $prompt, axis: .vertical)
                    .lineLimit(5...12)
                    .focused($isFocused)
                    .pasteImagesAsAttachments(into: attachments)
                if !attachments.isEmpty { AttachmentChips(composer: attachments) }
                HStack {
                    AttachmentSourceMenu(maxSelection: AttachmentLimits.maxPerMessage - attachments.readyFiles.count,
                                         onPhotos: { await attachments.add(photos: $0) },
                                         onFiles: { await attachments.add(files: $0) },
                                         onPaste: { await attachments.add(pasted: SystemPasteboard()) }) {
                        Label("Attach", systemImage: "paperclip")
                    }
                    .disabled(!attachments.canAddMore)
                }
            } header: {
                HStack {
                    Text("Prompt")
                    Spacer()
                    modelMenu
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("The agent writes a new SwiftUI project, builds it on this iPhone, and fixes compile errors up to 3 times. Then it opens, ready to use.")
                    Text(Self.keyLine(settings.model))
                }
            }
        }
        .navigationTitle("New with Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Start") { onStart(trimmed, attachments.readyFiles) }
                    .fontWeight(.semibold)
                    .disabled(!attachments.canSend(text: prompt))
            }
        }
        .navigationDestination(isPresented: $isPickingModel) {
            ModelPickerView(settings: settings, mode: .chat, selected: settings.model, onPick: settings.select)
        }
        .onAppear { isFocused = true }
        .onDisappear { attachments.discard() }
    }

    private var modelMenu: some View {
        Button { isPickingModel = true } label: {
            AgentModelBadge(model: settings.model, showsChevron: true)
        }
        .textCase(nil)
        .accessibilityLabel("Model: \(AgentModelBadge.name(settings.model))")
        .accessibilityHint("Opens the model list")
    }

    /// Whose key the chat spends.
    static func keyLine(_ model: AgentModel?) -> String {
        switch model?.provider {
        case nil: "Cost is estimated as the run goes."
        case .custom: "Uses your custom endpoint. Cost is estimated when it has prices."
        case let provider?: "Uses your \(provider.displayName) API key. Cost is estimated as the run goes."
        }
    }
}
