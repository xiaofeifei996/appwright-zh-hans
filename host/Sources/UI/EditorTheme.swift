import Runestone
import UIKit

/// Xcode-flavoured light and dark syntax themes for the Runestone editor. Colors are resolved
/// per appearance (not dynamic) because Runestone bakes them into its attributed lines;
/// `CodeEditorView` swaps the theme when the color scheme changes.
final class EditorTheme: Runestone.Theme {
    struct Palette {
        let background, text, gutterText, currentLine, hairline: UIColor
        let keyword, string, comment, number, type, function, property, attribute, constant: UIColor
    }

    static let fontSize: CGFloat = 13.5
    /// Code follows the text-size setting, but stops growing here so a line still holds a useful amount of code.
    static let maxFontSize: CGFloat = 24

    /// The code font size at a text-size category: 13.5 pt scaled like body text, capped.
    static func scaledFontSize(for category: UIContentSizeCategory) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        return min(UIFontMetrics(forTextStyle: .body).scaledValue(for: fontSize, compatibleWith: traits), maxFontSize)
    }

    static let light = Palette(
        background: .white,
        text: UIColor(hex: 0x1F1F24),
        gutterText: UIColor(hex: 0xA6A6AD),
        currentLine: UIColor(hex: 0xECF5FF),
        hairline: UIColor(hex: 0xE5E5EA),
        keyword: UIColor(hex: 0x9B2393),
        string: UIColor(hex: 0xC41A16),
        comment: UIColor(hex: 0x5D6C79),
        number: UIColor(hex: 0x1C00CF),
        type: UIColor(hex: 0x3900A0),
        function: UIColor(hex: 0x326D74),
        property: UIColor(hex: 0x326D74),
        attribute: UIColor(hex: 0x815F03),
        constant: UIColor(hex: 0x6C36A9))

    static let dark = Palette(
        background: UIColor(hex: 0x1F1F24),
        text: UIColor(hex: 0xDFDFE0),
        gutterText: UIColor(hex: 0x6C6C73),
        currentLine: UIColor(hex: 0x23252B),
        hairline: UIColor(hex: 0x2C2C31),
        keyword: UIColor(hex: 0xFF7AB2),
        string: UIColor(hex: 0xFF8170),
        comment: UIColor(hex: 0x7F8C98),
        number: UIColor(hex: 0xD9C97C),
        type: UIColor(hex: 0xDABAFF),
        function: UIColor(hex: 0x67B7A4),
        property: UIColor(hex: 0x67B7A4),
        attribute: UIColor(hex: 0xFFA14F),
        constant: UIColor(hex: 0xB281EB))

    let palette: Palette
    let isDark: Bool

    init(dark: Bool, sizeCategory: UIContentSizeCategory = .large) {
        isDark = dark
        palette = dark ? Self.dark : Self.light
        let size = Self.scaledFontSize(for: sizeCategory)
        font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        lineNumberFont = UIFont.monospacedDigitSystemFont(ofSize: size - 2, weight: .regular)
    }

    let font: UIFont
    let lineNumberFont: UIFont
    var textColor: UIColor { palette.text }
    var gutterBackgroundColor: UIColor { palette.background }
    var gutterHairlineColor: UIColor { palette.background }
    var lineNumberColor: UIColor { palette.gutterText }
    var selectedLineBackgroundColor: UIColor { palette.currentLine }
    var selectedLinesLineNumberColor: UIColor { palette.text }
    var selectedLinesGutterBackgroundColor: UIColor { palette.currentLine }
    var invisibleCharactersColor: UIColor { palette.gutterText }
    var pageGuideHairlineColor: UIColor { palette.hairline }
    var pageGuideBackgroundColor: UIColor { palette.background }
    var markedTextBackgroundColor: UIColor { palette.currentLine }

    func textColor(for highlightName: String) -> UIColor? {
        switch highlightName.split(separator: ".").first.map(String.init) ?? highlightName {
        case "keyword", "include", "conditional", "repeat", "exception": palette.keyword
        case "string", "character", "escape": palette.string
        case "comment", "spell": palette.comment
        case "number", "float", "boolean": palette.number
        case "type", "constructor": palette.type
        case "function", "method": palette.function
        case "property", "field", "parameter": palette.property
        case "attribute", "label": palette.attribute
        case "constant": palette.constant
        default: nil
        }
    }

    func fontTraits(for highlightName: String) -> FontTraits {
        highlightName.hasPrefix("keyword") ? .bold : []
    }

    @available(iOS 16, *)
    func highlightedRange(forFoundTextRange foundTextRange: NSRange, ofStyle style: UITextSearchFoundTextStyle) -> HighlightedRange? {
        let color: UIColor = style == .highlighted ? .systemYellow : .systemYellow.withAlphaComponent(0.25)
        return HighlightedRange(range: foundTextRange, color: color, cornerRadius: 2)
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
