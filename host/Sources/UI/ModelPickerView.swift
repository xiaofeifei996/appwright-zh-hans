import EditRunKit
import SwiftUI

/// The grouped model list: one section per usable provider, in a fixed order, with search when a provider has many
/// models (OpenRouter). Pushed from the new-chat sheet, Settings and the eval.
struct ModelPickerView: View {
    @State private var picker: ModelPickerModel
    let selected: AgentModel?
    let onPick: (AgentModel) -> Void

    /// The picker is made once per push, so search text survives the parent redrawing.
    init(settings: AgentSettingsModel, mode: ModelPickerModel.Mode, selected: AgentModel?, query: String = "",
         onPick: @escaping (AgentModel) -> Void) {
        let picker = settings.picker(mode, current: selected)
        picker.query = query
        _picker = State(initialValue: picker)
        self.selected = selected
        self.onPick = onPick
    }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        list
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .task { await picker.refreshStale() }
    }

    @ViewBuilder private var list: some View {
        let content = List {
            ForEach(picker.groups) { group in
                Section(group.title) {
                    ForEach(group.models, id: \.key) { row($0) }
                }
            }
        }
        .overlay { empty }
        if picker.showsSearch {
            content.searchable(text: Bindable(picker).query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        } else {
            content
        }
    }

    @ViewBuilder private var empty: some View {
        if picker.groups.isEmpty {
            if picker.query.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView("No Models Yet", systemImage: "cpu",
                                       description: Text("Add a provider's API key in Settings, then its models appear here."))
            } else {
                ContentUnavailableView.search(text: picker.query)
            }
        }
    }

    private func row(_ model: AgentModel) -> some View {
        let reason = picker.disabledReason(model)
        return Button {
            onPick(model)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayName).foregroundStyle(reason == nil ? .primary : .secondary)
                    if model.displayName != model.id {
                        Text(model.id).font(.caption).foregroundStyle(.secondary)
                    }
                    if let reason {
                        Text(reason).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if selected?.key == model.key {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(reason != nil)
        .accessibilityAddTraits(selected?.key == model.key ? .isSelected : [])
    }
}
