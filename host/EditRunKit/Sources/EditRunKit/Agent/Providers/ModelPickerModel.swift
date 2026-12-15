import Foundation
import Observation

/// The grouped model picker behind new chats, the settings model row and the eval: models from every provider that
/// can be used (a key, or a configured custom endpoint), in a fixed provider order, with search for long lists.
@MainActor @Observable
public final class ModelPickerModel {
    public enum Mode: Sendable { case chat, eval }

    public struct Group: Identifiable, Equatable, Sendable {
        public let provider: ModelProvider
        public let models: [AgentModel]
        public var id: ModelProvider { provider }
        public var title: String { provider.displayName }
    }

    /// Past this many models in one group, the picker shows a search field.
    public static let searchThreshold = 12
    public static let unpricedReason = "No prices, so the budget cap can't be enforced"

    public var query = ""
    /// Bumped after a refresh so views re-read the lists.
    public private(set) var revision = 0

    @ObservationIgnored private let mode: Mode
    @ObservationIgnored private let hasKey: (ModelProvider) -> Bool
    @ObservationIgnored private let models: (ModelProvider) -> [AgentModel]
    @ObservationIgnored private let refresh: @Sendable (ModelProvider) async -> Void
    @ObservationIgnored private let current: AgentModel?

    public init(mode: Mode, hasKey: @escaping (ModelProvider) -> Bool, models: @escaping (ModelProvider) -> [AgentModel],
                refresh: @escaping @Sendable (ModelProvider) async -> Void, current: AgentModel? = nil) {
        self.mode = mode; self.hasKey = hasKey; self.models = models; self.refresh = refresh; self.current = current
    }

    private var usableProviders: [ModelProvider] { ModelProvider.allCases.filter(hasKey) }

    /// Every usable provider's models, unfiltered; the current model stays in its group when its list dropped it.
    private var allGroups: [Group] {
        _ = revision
        return usableProviders.compactMap { provider in
            var list = models(provider)
            if let current, current.provider == provider, !list.contains(where: { $0.id == current.id }) { list.insert(current, at: 0) }
            return list.isEmpty ? nil : Group(provider: provider, models: list)
        }
    }

    public var showsSearch: Bool { allGroups.contains { $0.models.count > Self.searchThreshold } }

    /// The groups to show, filtered by `query` (case-insensitive, across ID and display name); empty groups drop out.
    public var groups: [Group] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return allGroups }
        return allGroups.compactMap { group in
            let matches = group.models.filter {
                $0.id.localizedCaseInsensitiveContains(needle) || $0.displayName.localizedCaseInsensitiveContains(needle)
            }
            return matches.isEmpty ? nil : Group(provider: group.provider, models: matches)
        }
    }

    /// Why a model can't be picked here, or nil. The eval needs prices to enforce its budget cap.
    public func disabledReason(_ model: AgentModel) -> String? {
        mode == .eval && model.prices == nil ? Self.unpricedReason : nil
    }

    /// Refetches each usable provider's list if it is stale (the store decides), then re-reads them.
    public func refreshStale() async {
        for provider in usableProviders { await refresh(provider) }
        revision += 1
    }
}
