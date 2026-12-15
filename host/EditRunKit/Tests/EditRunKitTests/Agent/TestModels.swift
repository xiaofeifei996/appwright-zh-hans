@testable import EditRunKit

/// The Anthropic models tests run on, resolved the way the app resolves them with no list loaded.
extension AgentModel {
    static let opus = ModelMetadataTable.resolve(provider: .anthropic, id: "claude-opus-5-5")
    static let sonnet = ModelMetadataTable.resolve(provider: .anthropic, id: "claude-sonnet-5-5")
    static let haiku = ModelMetadataTable.resolve(provider: .anthropic, id: "claude-haiku-5-5")
}
