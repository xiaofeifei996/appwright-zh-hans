import Runestone
import SwiftUI
import TreeSitterSwiftRunestone

/// Throwaway stage-3 Lab row: proves Runestone + the Tree-sitter Swift grammar link and highlight.
struct RunestoneLabView: UIViewRepresentable {
    static let sample = """
    import SwiftUI

    // Stage 3 lab: Swift highlighting via Tree-sitter
    struct Hello: View {
        let count = 42
        var body: some View {
            Text("Hello, \\(count)").font(.title)
        }
    }
    """

    func makeUIView(context: Context) -> TextView {
        let view = TextView()
        view.showLineNumbers = true
        view.isEditable = false
        view.setState(TextViewState(text: Self.sample, language: .swift))
        return view
    }

    func updateUIView(_ uiView: TextView, context: Context) {}
}
