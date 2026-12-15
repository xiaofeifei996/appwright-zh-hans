import Foundation
import TallyCore
import WordCore

/// A string only this package contains, so a linked app can be told to hold its code.
public let wordKitLinkedMarker = "wordkit-fixture-code-linked-from-package"

public struct WordSummary: Sendable {
    public let total: Int
    public let unique: Int
    public let top: [String]

    public var description: String { "\(total) words, \(unique) unique, top: \(top.joined(separator: ","))" }
}

public func summarize(_ text: String, top n: Int = 2) -> WordSummary {
    let tally = Tally(Words.split(text))
    return WordSummary(total: tally.total, unique: tally.map { _ in 1 }.count,
                       top: tally.top(n).map(\.element).sorted())
}
