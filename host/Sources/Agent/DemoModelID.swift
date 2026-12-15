import EditRunKit

/// Model IDs the scripted scenes and E2E scenarios record. Demo data only: the app's pickers list what each
/// provider's model list returns.
enum DemoModelID {
    static let opus = "claude-opus-5-5"
    static let sonnet = "claude-sonnet-5-5"
    static let haiku = "claude-haiku-5-5"

    static func anthropic(_ id: String) -> AgentModel { ModelMetadataTable.resolve(provider: .anthropic, id: id) }
}
