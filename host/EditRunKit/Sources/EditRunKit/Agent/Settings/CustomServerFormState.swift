import Foundation

/// The custom server form's editing state: what's typed, what was saved, and which errors to show. Pure; the view
/// owns one and the model's `saveCustom` stays the only writer.
public struct CustomServerFormState: Equatable, Sendable {
    public typealias Field = CustomEndpointDraft.Field

    public private(set) var draft: CustomEndpointDraft
    private var baseline: CustomEndpointDraft
    private var touched: Set<Field> = []
    private var serverErrors: [Field: String] = [:]
    private var showsAllErrors: Bool

    /// The form for the saved server, or an empty one. A saved server that no longer validates opens with its errors showing.
    public init(saved: CustomEndpointConfig?) {
        let base = saved.map(CustomEndpointDraft.init) ?? CustomEndpointDraft()
        draft = base; baseline = base
        if saved != nil, case .failure = base.validated() { showsAllErrors = true } else { showsAllErrors = false }
    }

    /// A form opened with values already typed (screenshot scenes), showing every error at once.
    public init(preset: CustomEndpointDraft) {
        draft = preset; baseline = CustomEndpointDraft(); showsAllErrors = true
    }

    /// Sets a value. A field that actually changed counts as edited, so its error may show.
    public mutating func set<Value: Equatable>(_ keyPath: WritableKeyPath<CustomEndpointDraft, Value>, to value: Value,
                                               touching field: Field? = nil) {
        guard draft[keyPath: keyPath] != value else { return }
        draft[keyPath: keyPath] = value
        serverErrors = [:]
        if let field { touched.insert(field) }
    }

    /// Keychain and other errors `saveCustom` returned; they clear on the next edit.
    public mutating func record(serverErrors errors: [Field: String]) { serverErrors = errors }

    /// After a successful save: the saved server is the new baseline and the typed key is gone.
    public mutating func markSaved(_ config: CustomEndpointConfig) {
        let base = CustomEndpointDraft(config)
        draft = base; baseline = base; touched = []; serverErrors = [:]; showsAllErrors = false
    }

    public var isDirty: Bool { draft != baseline }
    public var asksToDiscard: Bool { isDirty }
    public var canSave: Bool { isDirty && validationErrors.isEmpty }

    /// Every problem with the form as typed, including a malformed key that today only `saveCustom` rejects.
    public var validationErrors: [Field: String] {
        var errors: [Field: String] = [:]
        if case .failure(let invalid) = draft.validated() { errors = invalid.messages }
        let key = draft.key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, !ClaudeRequest.isWellFormed(key) { errors[.key] = AgentSettingsModel.malformedKeyMessage }
        return errors
    }

    /// The errors to show now: those of fields the user has edited (all of them for a preset or a saved server that needs
    /// attention), the empty required fields once the form is dirty so a disabled Save has a visible reason, and the server's.
    public var visibleErrors: [Field: String] {
        let shown = validationErrors.filter { showsAllErrors || touched.contains($0.key) || isUnfilledRequired($0.key) }
        return shown.merging(serverErrors) { _, server in server }
    }

    private func isUnfilledRequired(_ field: Field) -> Bool {
        guard isDirty else { return false }
        switch field {
        case .url: return draft.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .modelID: return draft.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return false
        }
    }
}
