import Foundation

extension ImportReport {
    /// "3 Swift files, 1 asset, 0 packages".
    public var countsLine: String {
        [Self.count(sourceCount, "Swift file"), Self.count(assetCount, "asset"), Self.count(packageCount, "package")]
            .joined(separator: ", ")
    }

    /// Skipped files counted by kind, in kind order, labels capitalized: ("Storyboards and XIBs", 2).
    public var skippedKinds: [(label: String, count: Int)] {
        skippedByKind.sorted { $0.key < $1.key }.map { (label: $0.key.label.prefix(1).uppercased() + $0.key.label.dropFirst(), count: $0.value) }
    }

    /// The whole report as plain text, for the Copy button.
    public var plainText: String {
        var sections = ["Imported \(countsLine)."]
        if !renames.isEmpty { sections.append(Self.section("Renamed", renames.map { "\($0.from) → \($0.to)" })) }
        let skipped = skippedKinds.map { "\($0.label): \($0.count)" } + skips.map { "\($0.path): \($0.reason.text)" }
        if !skipped.isEmpty { sections.append(Self.section("Skipped", skipped)) }
        if !warnings.isEmpty { sections.append(Self.section("Warnings", warnings.map(\.text))) }
        return sections.joined(separator: "\n\n")
    }

    private static func section(_ title: String, _ lines: [String]) -> String {
        ([title + ":"] + lines.map { "- " + $0 }).joined(separator: "\n")
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
