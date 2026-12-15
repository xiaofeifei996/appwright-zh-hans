import EditRunKit
import SwiftUI

/// A Settings row's icon: a white SF Symbol on a coloured tile. Generic symbols, never brand logos.
struct SettingsIcon: Equatable {
    let symbol: String
    let color: Color

    static let model = SettingsIcon(symbol: "cpu", color: .pink)
    static let anthropic = SettingsIcon(symbol: "sparkle", color: .orange)
    static let openAI = SettingsIcon(symbol: "circle.hexagongrid", color: .green)
    static let deepSeek = SettingsIcon(symbol: "water.waves", color: .blue)
    static let openRouter = SettingsIcon(symbol: "arrow.triangle.branch", color: .purple)
    static let custom = SettingsIcon(symbol: "server.rack", color: .gray)
    static let webSearch = SettingsIcon(symbol: "magnifyingglass", color: .teal)
    static let gitHub = SettingsIcon(symbol: "square.and.arrow.down", color: .cyan)
    static let signing = SettingsIcon(symbol: "lock.shield", color: .indigo)
    static let iosSDK = SettingsIcon(symbol: "shippingbox", color: .blue)
    static let version = SettingsIcon(symbol: "info.circle", color: .gray)
    static let acknowledgements = SettingsIcon(symbol: "doc.text", color: .gray)
    static let whatsNew = SettingsIcon(symbol: "sparkles", color: .orange)
    static let developer = SettingsIcon(symbol: "hammer", color: .gray)

    static func provider(_ provider: ModelProvider) -> SettingsIcon {
        switch provider {
        case .anthropic: .anthropic
        case .openai: .openAI
        case .deepseek: .deepSeek
        case .openrouter: .openRouter
        case .custom: .custom
        }
    }
}

/// The icon tile: a continuous rounded square that scales with Dynamic Type.
struct SettingsIconTile: View {
    let icon: SettingsIcon
    @ScaledMetric(relativeTo: .body) private var scaledSide = 29
    private static let maxSide: CGFloat = 60
    private var side: CGFloat { min(scaledSide, Self.maxSide) }

    var body: some View {
        Image(systemName: icon.symbol)
            .font(.system(size: side * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(icon.color.gradient, in: RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
            .accessibilityHidden(true)
    }
}
