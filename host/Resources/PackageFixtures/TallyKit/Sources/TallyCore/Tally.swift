import Foundation

/// Counts occurrences of hashable values.
public struct Tally<Element: Hashable>: Sequence {
    private var counts: [Element: Int] = [:]

    public init() {}

    public init<S: Sequence>(_ elements: S) where S.Element == Element {
        self.init()
        for element in elements { add(element) }
    }

    public mutating func add(_ element: Element, count: Int = 1) {
        counts[element, default: 0] += count
    }

    public subscript(element: Element) -> Int { counts[element] ?? 0 }

    public var total: Int { counts.values.reduce(0, +) }

    public func makeIterator() -> AnyIterator<(element: Element, count: Int)> {
        var inner = counts.sorted { $0.value > $1.value }.makeIterator()
        return AnyIterator { inner.next().map { (element: $0.key, count: $0.value) } }
    }

    public func top(_ n: Int) -> [(element: Element, count: Int)] { Array(self.prefix(n)) }
}

extension Tally: Sendable where Element: Sendable {}
