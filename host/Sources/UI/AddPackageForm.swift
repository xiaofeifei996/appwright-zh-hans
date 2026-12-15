import EditRunKit
import SwiftUI

/// The Add Package form: a GitHub URL, an optional version, then the progress line or the error. The fields lock while
/// the package resolves and downloads; Cancel abandons it.
struct AddPackageForm: View {
    @Bindable var model: PackagesModel
    @FocusState private var isURLFocused: Bool

    private var isAdding: Bool { if case .adding = model.activity { true } else { false } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://github.com/owner/repo", text: $model.draftURL)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isURLFocused)
                        .submitLabel(.next)
                    TextField("Version (optional)", text: $model.draftVersion)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(model.startAdd)
                } header: {
                    Text("Package")
                } footer: {
                    Text("Only GitHub packages work. Leave the version empty for the newest release, or enter 1.2.3 for exactly that "
                         + "one, or from: 1.2.0 for that release or any newer one below the next major.")
                }
                .disabled(isAdding)

                if let line = model.progressLine {
                    Section {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            ProgressView()
                            Text(line).font(.body)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } else if let error = model.error {
                    Section { PackageProblem(text: error) }
                }
            }
            .navigationTitle("Add Package")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: model.cancelForm) }
                ToolbarItem(placement: .confirmationAction) { Button("Add", action: model.startAdd).disabled(!model.canSubmitDraft) }
            }
            .interactiveDismissDisabled(isAdding)
            .onAppear { if model.draftURL.isEmpty { isURLFocused = true } }
        }
    }
}
