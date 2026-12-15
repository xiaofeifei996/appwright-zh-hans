import Foundation

/// Validates the model-supplied DocC path for `apple_docs` and builds the only URL the host will fetch.
/// Allowed: `^(documentation|design)/[a-z0-9_.:()/-]{1,160}$`, no `..`, no `//`, no trailing `/`.
public enum DocsPath {
    public static let maxTailLength = 160
    static let roots = ["documentation", "design"]
    static let host = "developer.apple.com"
    static let dataPrefix = "https://developer.apple.com/tutorials/data/"

    private static let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_.:()/-")

    public static func validate(_ raw: String) -> Result<String, ToolInputError> {
        // DocC paths are all lowercase, and models often capitalise type names (SwiftUI/Button).
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if path.hasPrefix("/") { path.removeFirst() }
        if path.hasSuffix(".json") { path.removeLast(".json".count) }
        let failure = ToolInputError("Invalid apple_docs path. Use a DocC path such as documentation/swiftui/button or design/human-interface-guidelines/buttons (lowercase, no URL, no \"..\").")

        guard let slash = path.firstIndex(of: "/"), roots.contains(String(path[..<slash])) else { return .failure(failure) }
        let tail = path[path.index(after: slash)...]
        guard !tail.isEmpty, tail.count <= maxTailLength,
              tail.allSatisfy({ allowed.contains($0) }),
              !path.contains(".."), !path.contains("//"), !path.hasSuffix("/")
        else { return .failure(failure) }
        return .success(path)
    }

    /// `path` must come from `validate`.
    public static func url(for path: String) -> URL {
        URL(string: dataPrefix + path + ".json")!
    }
}
