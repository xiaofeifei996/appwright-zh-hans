import Foundation

/// Turns the guest's `tree.txt` into the element summary the model reads next to a screenshot.
///
/// The guest writes `screen <w>x<h>` (points) on the first line, then one line per element:
/// `<2·depth spaces>[<n>] <Type> "<label or text>"[ = "<value>"] <x>,<y>,<w>,<h>[ control]` (P-11 adds the `[n]` id the
/// agent's steps name, and the value). Id lines are shown as `[n] Type "label"[ = "value"] (x,y w×h)`; any other line
/// passes through unchanged. The guest caps the file; the host caps again because it never trusts a file a guest wrote.
public enum ScreenTree {
    public static let defaultCap = 4096
    static let truncationMarker = "… (truncated)"
    /// Fewer `[n]` elements than this and the list can't be driven: SwiftUI without accessibility shows only the UIKit
    /// chrome around it (a navigation title, a back button), so the agent is told instead of left to guess.
    static let minimumElements = 2
    static let unavailableReason = "the app exposed too few accessibility elements. Use the screenshot; don't guess ids or labels."
    public static let unavailable = "Element list unavailable: \(unavailableReason)"

    /// The formatted summary, or nil when the header is missing or malformed.
    public static func summary(_ raw: String, cap: Int = defaultCap) -> String? {
        var lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first, let size = size(fromHeader: first) else { return nil }
        lines.removeFirst()
        lines = lines.map(formatted)
        while lines.last?.isEmpty == true { lines.removeLast() }

        let header = "Screen (\(size.width)×\(size.height) pt):"
        let notice = lines.filter(isIdLine).count < minimumElements ? ["\n" + unavailable] : []
        let full = ([header] + lines).joined(separator: "\n") + notice.joined()
        guard full.utf8.count > cap else { return full }

        // Reserve room for the marker line (and the notice), then keep whole lines while they fit.
        let budget = cap - ("\n" + truncationMarker).utf8.count - notice.joined().utf8.count
        var kept = header
        for line in lines {
            let next = kept + "\n" + line
            guard next.utf8.count <= budget else { break }
            kept = next
        }
        return kept + "\n" + truncationMarker + notice.joined()
    }

    /// A formatted line that names an element a step can use.
    private static func isIdLine(_ line: String) -> Bool {
        line.drop { $0 == " " }.range(of: #"^\[\d+\] "#, options: .regularExpression) != nil && line.hasSuffix(")")
    }

    private static func size(fromHeader line: String) -> (width: String, height: String)? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "screen" else { return nil }
        let dims = parts[1].split(separator: "x", omittingEmptySubsequences: false)
        guard dims.count == 2, dims.allSatisfy(isNumber) else { return nil }
        return (String(dims[0]), String(dims[1]))
    }

    private static func isNumber(_ text: Substring) -> Bool {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count) else { return false }
        return pieces.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    /// An id line in the model's form; any line that isn't exactly one comes back unchanged.
    static func formatted(_ line: String) -> String {
        let indent = line.prefix { $0 == " " }
        let body = line.dropFirst(indent.count)
        guard body.first == "[", let close = body.firstIndex(of: "]") else { return line }
        let digits = body[body.index(after: body.startIndex)..<close]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return line }
        var words = body[body.index(after: close)...].split(separator: " ", omittingEmptySubsequences: false)
        guard words.first == "" else { return line }   // a single space after `]`
        if words.last == "control" { words.removeLast() }
        guard words.count >= 3, let geometry = words.popLast(), let frame = frame(geometry) else { return line }
        let element = words.joined(separator: " ")
        guard element.count > 1, element.dropFirst().first != " " else { return line }
        return "\(indent)[\(digits)]\(element) (\(frame.x),\(frame.y) \(frame.w)×\(frame.h))"
    }

    private static func frame(_ text: Substring) -> (x: Int, y: Int, w: Int, h: Int)? {
        let numbers = text.split(separator: ",", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard numbers.count == 4 else { return nil }
        return (numbers[0], numbers[1], numbers[2], numbers[3])
    }
}
