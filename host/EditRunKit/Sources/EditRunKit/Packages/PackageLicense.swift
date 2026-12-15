import Foundation

/// A short license name for the UI and the agent's summary, read from the package's license file.
public enum PackageLicense {
    private static let fileNames = ["LICENSE", "LICENSE.md", "LICENSE.txt", "LICENSE.rst", "License", "License.md", "License.txt",
                                    "COPYING", "COPYING.md", "COPYING.txt", "UNLICENSE"]

    public static func name(inDirectory directory: URL) -> String? {
        for file in fileNames {
            guard let text = try? String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8) else { continue }
            return name(of: text)
        }
        return nil
    }

    static func name(of text: String) -> String? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        let title = first.drop { $0 == "#" || $0 == " " || $0 == "=" || $0 == "*" }
        let head = lines.prefix(6).joined(separator: "\n").lowercased()
        let body = lines.prefix(60).joined(separator: " ").lowercased()

        if title.lowercased().hasPrefix("apache license") { return head.contains("version 2.0") ? "Apache 2.0" : "Apache" }
        if title.lowercased().contains("mit license") { return "MIT" }
        if title.lowercased().contains("bsd 3") || title.lowercased().contains("3-clause") { return "BSD 3-Clause" }
        if title.lowercased().contains("bsd 2") || title.lowercased().contains("2-clause") { return "BSD 2-Clause" }
        if title.lowercased().contains("bsd") { return "BSD" }
        if title.lowercased().hasPrefix("mozilla public license") { return head.contains("2.0") ? "MPL 2.0" : "MPL" }
        // No recognisable title: the licenses most often pasted without one, found by their operative sentence.
        if body.contains("permission is hereby granted, free of charge") { return "MIT" }
        if body.contains("redistribution and use in source and binary forms") {
            return body.contains("neither the name") || body.contains("3. ") ? "BSD 3-Clause" : "BSD 2-Clause"
        }
        return String(title.prefix(40)).trimmingCharacters(in: .whitespaces)
    }
}
