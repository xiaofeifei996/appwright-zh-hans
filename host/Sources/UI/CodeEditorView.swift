import EditRunKit
import Runestone
import SwiftUI
import TreeSitterSwiftRunestone

/// Runestone `TextView` for one Swift file: line numbers, Tree-sitter highlighting, monospaced
/// font, light/dark theme, diagnostic highlights and one-shot jumps.
struct CodeEditorView: UIViewRepresentable {
    let file: String
    let text: String
    let highlights: [EditorHighlight]
    let jump: EditorJump?
    /// False while the agent edits the project.
    var isEditable = true
    let onTextChange: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    /// Read so a text-size change re-runs `updateUIView`, which re-themes the font.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let errorColor = UIColor.systemRed.withAlphaComponent(0.22)
    static let warningColor = UIColor.systemYellow.withAlphaComponent(0.32)

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TextView {
        let view = TextView()
        view.editorDelegate = context.coordinator
        view.showLineNumbers = true
        view.lineSelectionDisplayType = .line
        view.isLineWrappingEnabled = true
        view.lineHeightMultiplier = 1.3
        view.gutterLeadingPadding = 12
        view.gutterTrailingPadding = 10
        view.textContainerInset = UIEdgeInsets(top: 10, left: 4, bottom: 24, right: 12)
        view.indentStrategy = .space(length: 4)
        view.characterPairs = Self.characterPairs
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.spellCheckingType = .no
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.isFindInteractionEnabled = true
        return view
    }

    func updateUIView(_ view: TextView, context: Context) {
        _ = dynamicTypeSize
        let coordinator = context.coordinator
        coordinator.onTextChange = onTextChange
        if view.isEditable != isEditable {
            view.isEditable = isEditable
            if !isEditable { view.resignFirstResponder() }
        }
        let isDark = colorScheme == .dark
        let sizeCategory = view.traitCollection.preferredContentSizeCategory
        let theme = EditorTheme(dark: isDark, sizeCategory: sizeCategory)

        if coordinator.file != file {
            coordinator.file = file
            coordinator.isDark = isDark
            coordinator.sizeCategory = sizeCategory
            apply(theme, to: view)
            view.setState(TextViewState(text: text, theme: theme, language: .swift))
            coordinator.appliedHighlights = nil
        } else if view.text != text {
            // Changed outside the editor (e.g. scripted); edits typed here already match.
            coordinator.isDark = isDark
            coordinator.sizeCategory = sizeCategory
            apply(theme, to: view)
            view.setState(TextViewState(text: text, theme: theme, language: .swift))
            coordinator.appliedHighlights = nil
        } else if coordinator.isDark != isDark || coordinator.sizeCategory != sizeCategory {
            coordinator.isDark = isDark
            coordinator.sizeCategory = sizeCategory
            apply(theme, to: view)
            view.theme = theme
        }

        if coordinator.appliedHighlights != highlights {
            coordinator.appliedHighlights = highlights
            view.highlightedRanges = highlights.map { Self.highlightedRange($0, textLength: (view.text as NSString).length) }
        }

        if let jump, jump.file == file, coordinator.lastJumpID != jump.id {
            coordinator.lastJumpID = jump.id
            DispatchQueue.main.async {
                view.goToLine(jump.lineIndex)
                let length = (view.text as NSString).length
                view.selectedRange = Self.clamp(jump.range, to: length)
            }
        }
    }

    private func apply(_ theme: EditorTheme, to view: TextView) {
        view.backgroundColor = theme.palette.background
        view.insertionPointColor = .tintColor
        view.selectionBarColor = .tintColor
        view.selectionHighlightColor = UIColor.tintColor.withAlphaComponent(0.2)
    }

    static func highlightedRange(_ highlight: EditorHighlight, textLength: Int) -> HighlightedRange {
        HighlightedRange(id: highlight.id, range: clamp(highlight.range, to: textLength),
                         color: highlight.severity == .error ? errorColor : warningColor, cornerRadius: 3)
    }

    static func clamp(_ range: NSRange, to length: Int) -> NSRange {
        let location = min(max(range.location, 0), length)
        return NSRange(location: location, length: min(max(range.length, 0), length - location))
    }

    static let characterPairs: [CharacterPair] = [
        BasicCharacterPair(leading: "(", trailing: ")"),
        BasicCharacterPair(leading: "{", trailing: "}"),
        BasicCharacterPair(leading: "[", trailing: "]"),
        BasicCharacterPair(leading: "\"", trailing: "\""),
    ]

    final class Coordinator: TextViewDelegate {
        var file: String?
        var isDark: Bool?
        var sizeCategory: UIContentSizeCategory?
        var appliedHighlights: [EditorHighlight]?
        var lastJumpID: UUID?
        var onTextChange: ((String) -> Void)?

        func textViewDidChange(_ textView: TextView) {
            onTextChange?(textView.text)
        }
    }
}

private struct BasicCharacterPair: CharacterPair {
    let leading: String
    let trailing: String
}
