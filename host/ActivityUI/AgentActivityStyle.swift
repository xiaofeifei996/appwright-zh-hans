import AgentActivityModel
import SwiftUI

// Colours for the agent Live Activity. Compiled into the app (the `agent-activity` gallery) and the widget extension,
// so both draw exactly the same thing. Only semantic colours are used for text and surfaces, so light and dark work
// without a branch; the project's tint arrives as a hex string in the activity's attributes.

extension Color {
    /// `#RRGGBB`. Anything else gives the accent colour, so a bad payload still draws.
    init(activityHex hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { self = .accentColor; return }
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255, opacity: 1)
    }

    /// White glyphs on dark tints, near-black on light ones (yellow, mint, cyan), by relative luminance.
    static func activityGlyph(onHex hex: String) -> Color {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return .white }
        let red = Double((value >> 16) & 0xFF) / 255, green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.62 ? Color.black.opacity(0.72) : .white
    }
}

extension AgentActivityState.Phase {
    /// What the phase's symbol and label are drawn in. The project's tint colours the quiet phases; the ones that
    /// need attention or report a result use the system colours people already read that way.
    func color(tint: Color) -> Color {
        switch self {
        case .thinking, .editing: tint
        case .building: .orange
        case .asking: .blue
        case .readyToTest, .done: .green
        case .failed: .red
        case .stopped: .secondary
        }
    }

    /// The request is over: nothing is working any more.
    var isFinished: Bool { self == .done || self == .failed || self == .stopped }
}
