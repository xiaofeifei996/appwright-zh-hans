import Foundation

/// A release version. Only plain `1.2.3` tags (with an optional lowercase `v`) are versions; pre-releases, build
/// metadata and anything else are ignored, so tags like `1.0.0-beta` and `release-1` never get picked.
public struct SemanticVersion: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int, minor: Int, patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int) { self.major = major; self.minor = minor; self.patch = patch }

    public init?(tag: String) {
        let text = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.map { part -> Int? in
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        guard let major = numbers[0], let minor = numbers[1], let patch = numbers[2] else { return nil }
        self.init(major, minor, patch)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}

/// Which versions of a package are acceptable: a range with an inclusive lower bound and an upper bound that is
/// exclusive or inclusive. An exact version is the closed range `[v, v]`. `from: "0.3.0"` is `0.3.0 ..< 1.0.0`, as in SwiftPM.
public struct VersionRequirement: Hashable, Sendable, CustomStringConvertible {
    public let lower: SemanticVersion
    public let upper: SemanticVersion?
    public let isUpperInclusive: Bool

    private init(lower: SemanticVersion, upper: SemanticVersion?, inclusive: Bool) {
        self.lower = lower; self.upper = upper; self.isUpperInclusive = inclusive
    }

    /// Every release.
    public static let any = VersionRequirement(lower: SemanticVersion(0, 0, 0), upper: nil, inclusive: false)

    public static func exact(_ version: SemanticVersion) -> VersionRequirement {
        VersionRequirement(lower: version, upper: version, inclusive: true)
    }

    public static func range(_ lower: SemanticVersion, upTo upper: SemanticVersion, inclusive: Bool) -> VersionRequirement {
        VersionRequirement(lower: lower, upper: upper, inclusive: inclusive)
    }

    public static func upToNextMajor(from version: SemanticVersion) -> VersionRequirement {
        .range(version, upTo: SemanticVersion(version.major + 1, 0, 0), inclusive: false)
    }

    public static func upToNextMinor(from version: SemanticVersion) -> VersionRequirement {
        .range(version, upTo: SemanticVersion(version.major, version.minor + 1, 0), inclusive: false)
    }

    public var isEmpty: Bool {
        guard let upper else { return false }
        return upper < lower || (upper == lower && !isUpperInclusive)
    }

    public func contains(_ version: SemanticVersion) -> Bool {
        guard version >= lower else { return false }
        guard let upper else { return true }
        return isUpperInclusive ? version <= upper : version < upper
    }

    /// The versions acceptable to both, or nil when there are none.
    public func intersection(_ other: VersionRequirement) -> VersionRequirement? {
        let lower = max(self.lower, other.lower)
        let upper: SemanticVersion?
        let inclusive: Bool
        switch (self.upper, other.upper) {
        case (nil, nil): upper = nil; inclusive = false
        case (let a?, nil): upper = a; inclusive = isUpperInclusive
        case (nil, let b?): upper = b; inclusive = other.isUpperInclusive
        case (let a?, let b?):
            if a < b { upper = a; inclusive = isUpperInclusive }
            else if b < a { upper = b; inclusive = other.isUpperInclusive }
            else { upper = a; inclusive = isUpperInclusive && other.isUpperInclusive }
        }
        let result = VersionRequirement(lower: lower, upper: upper, inclusive: inclusive)
        return result.isEmpty ? nil : result
    }

    public func newest(in versions: [SemanticVersion]) -> SemanticVersion? {
        versions.filter(contains).max()
    }

    /// Reads the tool syntax: `1.2.3`, `exact: 1.2.3`, `from: 1.2.0`, `upToNextMinor: 1.2.0`, `1.0.0..<2.0.0`, `1.0.0...2.0.0`.
    public static func parse(_ text: String) -> VersionRequirement? {
        let text = text.trimmingCharacters(in: .whitespaces)
        func version(_ s: String) -> SemanticVersion? { SemanticVersion(tag: s.trimmingCharacters(in: .whitespaces)) }
        if let colon = text.firstIndex(of: ":") {
            guard let v = version(String(text[text.index(after: colon)...])) else { return nil }
            switch text[..<colon].trimmingCharacters(in: .whitespaces) {
            case "from", "upToNextMajor": return .upToNextMajor(from: v)
            case "upToNextMinor": return .upToNextMinor(from: v)
            case "exact": return .exact(v)
            default: return nil
            }
        }
        for (separator, inclusive) in [("...", true), ("..<", false)] {
            guard let r = text.range(of: separator) else { continue }
            guard let low = version(String(text[..<r.lowerBound])), let high = version(String(text[r.upperBound...])) else { return nil }
            let result = VersionRequirement.range(low, upTo: high, inclusive: inclusive)
            return result.isEmpty ? nil : result
        }
        return version(text).map(VersionRequirement.exact)
    }

    /// The tool syntax `parse` reads back: `from: 1.2.0`, `exact: 1.2.3`, `1.0.0..<1.5.0`, `1.0.0...2.0.0`.
    public var syntax: String {
        guard let upper else { return "from: \(lower)" }
        if upper == lower && isUpperInclusive { return "exact: \(lower)" }
        if !isUpperInclusive && upper == SemanticVersion(lower.major + 1, 0, 0) { return "from: \(lower)" }
        return "\(lower)\(isUpperInclusive ? "..." : "..<")\(upper)"
    }

    public var description: String {
        guard let upper else { return "any release" }
        if upper == lower && isUpperInclusive { return lower.description }
        return "\(lower) \(isUpperInclusive ? "..." : "..<") \(upper)"
    }
}
