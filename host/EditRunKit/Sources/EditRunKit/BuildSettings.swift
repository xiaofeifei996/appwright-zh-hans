import Foundation

public enum SwiftLanguageMode: Int, Codable, CaseIterable, Sendable {
    case five = 5, six = 6
}

public enum StrictConcurrency: String, Codable, CaseIterable, Sendable {
    case minimal, targeted, complete
}

public enum Optimization: String, Codable, CaseIterable, Sendable {
    case debug, release
}

public enum BuildSettingError: Error, Equatable, LocalizedError {
    case invalidValue(key: String, value: String, allowed: String)
    case invalidFlagName(String)
    case tooManyFlags(Int)
    case flagTooLong(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidValue(key, value, allowed): "“\(value)” isn't a valid value for \(key). Use \(allowed)."
        case .invalidFlagName(let n): "“\(n)” isn't a valid flag name. Use letters, digits and underscores, starting with a letter or underscore."
        case .tooManyFlags(let max): "A project can have at most \(max) custom flags."
        case .flagTooLong(let n): "The flag name “\(n)” is too long."
        }
    }
}

/// The compiler settings a project chooses for its app module. Stored in `project.json` under `build`; a missing
/// key means its default, so older manifests build exactly as before. Packages keep their own manifest settings.
public struct BuildSettings: Codable, Equatable, Sendable {
    public var swiftMode: SwiftLanguageMode
    /// What the user last picked. Swift 6 forces Complete without losing this, so going back to 5 restores it.
    public var strictConcurrency: StrictConcurrency
    public var optimization: Optimization
    /// Active compilation conditions (`-D NAME`), names only.
    public var customFlags: [String]
    /// The iOS SDK version the project builds against, snapshotted from the global default when it was made.
    public var sdkVersion: String

    /// The only SDK there was before projects chose one, so what a manifest without the key means.
    public static let legacySDKVersion = "27.2"

    public static let `default` = BuildSettings()
    public static let maxFlagCount = 32
    public static let maxFlagLength = 64

    public init(swiftMode: SwiftLanguageMode = .five, strictConcurrency: StrictConcurrency = .minimal,
                optimization: Optimization = .debug, customFlags: [String] = [],
                sdkVersion: String = BuildSettings.legacySDKVersion) {
        self.swiftMode = swiftMode
        self.strictConcurrency = strictConcurrency
        self.optimization = optimization
        self.customFlags = customFlags
        self.sdkVersion = sdkVersion
    }

    private enum CodingKeys: String, CodingKey { case swiftMode, strictConcurrency, optimization, customFlags, sdkVersion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(swiftMode: try c.decodeIfPresent(SwiftLanguageMode.self, forKey: .swiftMode) ?? .five,
                  strictConcurrency: try c.decodeIfPresent(StrictConcurrency.self, forKey: .strictConcurrency) ?? .minimal,
                  optimization: try c.decodeIfPresent(Optimization.self, forKey: .optimization) ?? .debug,
                  customFlags: try c.decodeIfPresent([String].self, forKey: .customFlags) ?? [],
                  sdkVersion: try c.decodeIfPresent(String.self, forKey: .sdkVersion) ?? Self.legacySDKVersion)
    }

    /// What the compiler is told: Swift 6 always checks concurrency completely.
    public var effectiveConcurrency: StrictConcurrency {
        swiftMode == .six ? .complete : strictConcurrency
    }

    /// One plain line naming every setting, for the agent prompt and change notes.
    public var summary: String {
        var parts = ["Swift \(swiftMode.rawValue) language mode",
                     "\(effectiveConcurrency.rawValue) strict concurrency",
                     optimization == .release ? "release optimization (-O)" : "debug optimization (-Onone)"]
        parts.append(customFlags.isEmpty ? "no custom flags" : "custom flags \(customFlags.joined(separator: ", "))")
        parts.append("iOS \(sdkVersion) SDK")
        return parts.joined(separator: ", ")
    }

    /// A copy building against another SDK version.
    public func withSDKVersion(_ version: String) -> BuildSettings {
        var copy = self
        copy.sdkVersion = version
        return copy
    }

    /// `[A-Za-z_][A-Za-z0-9_]*`, ASCII only.
    public static func isValidFlagName(_ name: String) -> Bool {
        guard let first = name.utf8.first else { return false }
        func isLetter(_ b: UInt8) -> Bool { (65...90).contains(b) || (97...122).contains(b) || b == 95 }
        return isLetter(first) && name.utf8.allSatisfy { isLetter($0) || (48...57).contains($0) }
    }

    /// The tool and UI vocabulary for a setting.
    public enum Key: String, CaseIterable, Sendable {
        case swiftVersion = "swift_version"
        case strictConcurrency = "strict_concurrency"
        case optimization
        case customFlags = "custom_flags"

        public var title: String {
            switch self {
            case .swiftVersion: "Swift language mode"
            case .strictConcurrency: "Strict concurrency"
            case .optimization: "Optimization"
            case .customFlags: "Custom flags"
            }
        }
    }

    /// The setting's value as plain words, for confirmations ("6", "release", "SHOW_X, B", "none").
    public func valueDescription(for key: Key) -> String {
        switch key {
        case .swiftVersion: String(swiftMode.rawValue)
        case .strictConcurrency: strictConcurrency.rawValue
        case .optimization: optimization.rawValue
        case .customFlags: customFlags.isEmpty ? "none" : customFlags.joined(separator: ", ")
        }
    }

    /// A copy with one setting changed; the single validation path for the UI and the agent tool.
    public func setting(_ key: Key, to value: String) throws(BuildSettingError) -> BuildSettings {
        var copy = self
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch key {
        case .swiftVersion:
            guard let mode = Int(v).flatMap(SwiftLanguageMode.init(rawValue:)) else {
                throw .invalidValue(key: key.rawValue, value: v, allowed: "5 or 6")
            }
            copy.swiftMode = mode
        case .strictConcurrency:
            guard let c = StrictConcurrency(rawValue: v.lowercased()) else {
                throw .invalidValue(key: key.rawValue, value: v, allowed: "minimal, targeted or complete")
            }
            copy.strictConcurrency = c
        case .optimization:
            guard let o = Optimization(rawValue: v.lowercased()) else {
                throw .invalidValue(key: key.rawValue, value: v, allowed: "debug or release")
            }
            copy.optimization = o
        case .customFlags:
            copy.customFlags = try Self.parseFlags(v)
        }
        return copy
    }

    private static func parseFlags(_ text: String) throws(BuildSettingError) -> [String] {
        var seen = Set<String>(), names: [String] = []
        for name in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) {
            guard name.count <= maxFlagLength else { throw .flagTooLong(name) }
            guard isValidFlagName(name) else { throw .invalidFlagName(name) }
            if seen.insert(name).inserted { names.append(name) }
        }
        guard names.count <= maxFlagCount else { throw .tooManyFlags(maxFlagCount) }
        return names
    }
}
