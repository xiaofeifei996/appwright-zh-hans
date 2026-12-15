import EditRunKit
import SwiftUI

/// "Import from GitHub": one field for `owner/repo` or a github.com link, progress while it downloads, and the error
/// inline when it fails. A collision or a finished import closes the sheet; the project list takes it from there.
struct GitHubImportSheet: View {
    let model: ProjectImportModel
    let hasToken: Bool
    var initialText = ""

    @State private var text = ""
    @FocusState private var isFieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var canStart: Bool { !model.isWorking && !text.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Repository", text: $text, prompt: Text("owner/repo or a GitHub link"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(start)
                        .focused($isFieldFocused)
                        .disabled(model.isWorking)
                } footer: {
                    Text(hasToken
                         ? "Private repos use the token saved in Settings › GitHub."
                         : "Public repos need no account. To import a private repo, add a token in Settings › GitHub.")
                }
                if model.isWorking {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(ImportProgressText.text(for: model.phase))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if case .failed(let message) = model.phase {
                    Section {
                        Label {
                            Text(message)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("Import from GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        model.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import", action: start)
                        .disabled(!canStart)
                        .modifier(ProminentConfirmation())
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(model.isWorking)
        .onAppear {
            if text.isEmpty { text = initialText }
            isFieldFocused = initialText.isEmpty
        }
    }

    private func start() {
        guard canStart else { return }
        isFieldFocused = false
        model.importGitHub(text)
    }
}

/// The confirmation action drawn prominent, as iOS 26 draws a sheet's primary action.
private struct ProminentConfirmation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.buttonStyle(.glassProminent) } else { content.fontWeight(.semibold) }
    }
}

/// What an import in flight is doing, in a few words.
enum ImportProgressText {
    static func text(for phase: ProjectImportModel.Phase) -> String {
        switch phase {
        case .fetching: "Downloading…"
        case .mapping: "Reading files…"
        case .committing: "Creating the project…"
        default: ""
        }
    }
}
