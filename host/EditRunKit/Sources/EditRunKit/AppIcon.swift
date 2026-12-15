import Foundation

/// Fixed palette of app tints. Raw values are persisted; the order is part of the derived-icon contract.
public enum AppTint: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown
}

/// The symbol and tint shown for an app on the home screen.
public struct AppIcon: Codable, Equatable, Sendable {
    public static let defaultSymbol = "app.fill"

    public var symbol: String
    public var tint: AppTint

    public init(symbol: String, tint: AppTint) {
        self.symbol = symbol
        self.tint = tint
    }

    /// Deterministic icon for a project that has none stored: generic symbol, tint from the name.
    public static func derived(from name: String) -> AppIcon {
        let tints = AppTint.allCases
        return AppIcon(symbol: defaultSymbol, tint: tints[Int(fnv1a64(name) % UInt64(tints.count))])
    }

    /// FNV-1a 64 over the UTF-8 bytes. Stable across processes, unlike `hashValue`.
    static func fnv1a64(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }
}
