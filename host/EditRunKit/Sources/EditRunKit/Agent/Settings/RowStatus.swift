import Foundation

/// The short status a Settings row shows on its trailing side: text, a tone, and an optional icon so colour never
/// carries meaning alone. Pure: every state of every row maps here.
public struct RowStatus: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case secondary, critical, warning }

    public let text: String
    public let tone: Tone
    /// An SF Symbol shown beside the text. Always set for `.critical` and `.warning`.
    public let symbol: String?
    /// Shows a spinner beside the text.
    public let isBusy: Bool

    public init(text: String, tone: Tone = .secondary, symbol: String? = nil, isBusy: Bool = false) {
        self.text = text; self.tone = tone; self.symbol = symbol; self.isBusy = isBusy
    }

    static let warningSymbol = "exclamationmark.triangle.fill"

    static let addKey = RowStatus(text: "Add Key")
    static let rejected = RowStatus(text: "Key Rejected", tone: .critical, symbol: "xmark.octagon.fill")
    static let checking = RowStatus(text: "Checking…", isBusy: true)
    static let checkFailed = RowStatus(text: "Check Failed", tone: .warning, symbol: warningSymbol)

    static func models(_ count: Int) -> String { count == 1 ? "1 model" : "\(count) models" }

    /// A built-in provider's row, from its key and list state.
    public static func provider(_ status: ProvidersSettingsModel.Status) -> RowStatus {
        switch status {
        case .noKey: .addKey
        case .unchecked: RowStatus(text: "Not Checked")
        case .checking: .checking
        case .valid(let count, _): RowStatus(text: count == 0 ? "Ready" : models(count))
        case .invalid: .rejected
        case .failed: .checkFailed
        case .offline(let count, _, _): RowStatus(text: "\(models(count)), offline")
        }
    }

    /// Anthropic's row. Its check returns no model count, so a good key reads "Ready".
    public static func anthropic(hasKey: Bool, testState: AgentSettingsModel.TestState) -> RowStatus {
        guard hasKey else { return .addKey }
        switch testState {
        case .idle: return RowStatus(text: "Not Checked")
        case .testing: return .checking
        case .valid: return RowStatus(text: "Ready")
        case .invalid: return .rejected
        case .failed: return .checkFailed
        }
    }

    /// The custom server's row; nil when none is configured. "Needs Attention" when the saved settings no longer
    /// validate, otherwise the same rows as a built-in provider.
    public static func customServer(config: CustomEndpointConfig?, status: ProvidersSettingsModel.Status) -> RowStatus? {
        guard let config else { return nil }
        guard case .success = CustomEndpointDraft(config).validated() else {
            return RowStatus(text: "Needs Attention", tone: .warning, symbol: warningSymbol)
        }
        return provider(status)
    }

    public static func webSearch(hasKey: Bool) -> RowStatus { hasKey ? RowStatus(text: "On") : .addKey }

    public static func signing(hasCertificate: Bool, isRuntimeInstalled: Bool) -> RowStatus {
        hasCertificate && isRuntimeInstalled
            ? RowStatus(text: "Ready")
            : RowStatus(text: "Needs Setup", tone: .warning, symbol: warningSymbol)
    }
}
