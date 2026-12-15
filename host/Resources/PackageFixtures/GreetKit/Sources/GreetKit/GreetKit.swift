import Foundation

/// A string only this package's code contains, so a packaged executable can be checked for the package being linked in.
public let greetKitLinkedMarker = "greetkit-fixture-code-linked-from-package"

public enum Greeter {
    /// The first line of `greeting.txt`, read through `Bundle.module`.
    public static var greeting: String {
        guard let url = Bundle.module.url(forResource: "greeting", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `hello` from the package's own `Localizable.strings`, in the language the app runs in.
    public static var localizedHello: String {
        Bundle.module.localizedString(forKey: "hello", value: nil, table: nil)
    }
}
