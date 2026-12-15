import EditRunKit
import SwiftUI

/// New Project: a name and a starter template. Create stays off until the name is usable.
struct NewProjectSheet: View {
    let onCreate: (String, ProjectTemplate) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var template: ProjectTemplate
    @State private var errorMessage: String?

    init(initialTemplate: ProjectTemplate = .blank, onCreate: @escaping (String, ProjectTemplate) throws -> Void) {
        self.onCreate = onCreate
        _template = State(initialValue: initialTemplate)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name", text: $name)
                        .submitLabel(.done)
                }
                Section("Template") {
                    ForEach(ProjectTemplate.allCases, id: \.self) { option in
                        TemplateRow(template: option, isSelected: option == template) { template = option }
                    }
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create).disabled(!NameDraft.isSubmittable(name))
                }
            }
            .alert("Couldn't Create Project", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.large])
    }

    private func create() {
        do {
            try onCreate(name, template)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct TemplateRow: View {
    let template: ProjectTemplate
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(template.name).font(.body).foregroundStyle(.primary)
                    Text(template.summary).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
