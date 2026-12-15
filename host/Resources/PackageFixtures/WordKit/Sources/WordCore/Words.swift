import Foundation

public enum Words {
    /// Lowercased words of `text`, split on anything that is not a letter or digit.
    public static func split(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
