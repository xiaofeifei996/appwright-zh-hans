import Foundation

public enum ModuleName {
    private static let fallback = "App"

    /// Derives a valid Swift module identifier from a project name.
    /// Non-ASCII-alphanumerics split words; words are capitalised and joined; names that are
    /// empty or start with a digit get an `App` prefix; names in `reserved` get an `App` suffix.
    public static func derive(projectName: String, reserved: Set<String>) -> String {
        let words = projectName
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
        var name = words.joined()
        if name.isEmpty { return fallback }
        if name.first?.isNumber == true { name = fallback + name }
        if reserved.contains(name) { name += fallback }
        return name
    }
}
