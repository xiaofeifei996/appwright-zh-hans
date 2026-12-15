import Foundation

/// What guest apps are compiled and linked for. The minimum iOS follows the phone (capped at the installed SDK), so
/// apps can use any API the phone has without an availability check. One resolution feeds the build triple, the
/// link's platform version, the guest's `MinimumOSVersion` and the agent prompt.
public enum GuestTarget {
    public enum Source: Equatable, Sendable {
        case thisDevice, simulator, sdk
    }

    public struct Resolved: Equatable, Sendable {
        /// `major.minor`, used for the triple, `-platform_version` and `MinimumOSVersion`.
        public let minOS: String
        /// The SDK's own version for `-platform_version`; falls back to `minOS` when the SDK doesn't say.
        public let sdkVersion: String
        public let source: Source

        public init(minOS: String, sdkVersion: String, source: Source) {
            self.minOS = minOS
            self.sdkVersion = sdkVersion
            self.source = source
        }

        /// Plain-language origin for Build Settings and the agent prompt.
        public var sourceDescription: String {
            switch source {
            case .thisDevice: "this iPhone"
            case .simulator: "Simulator"
            case .sdk: "iOS SDK"
            }
        }

        /// "27.2 (this iPhone)".
        public var label: String { "\(minOS) (\(sourceDescription))" }
    }

    /// `major.minor` of the lower of the device and SDK versions. An unreadable SDK version (nil, or "bundled")
    /// leaves the device version.
    public static func minimumOS(deviceOS: OperatingSystemVersion, sdkVersion: String?) -> String {
        format(lower(deviceOS, sdkVersion).version)
    }

    public static func resolve(platform: BuildPlatform, deviceOS: OperatingSystemVersion, sdkVersion: String?) -> Resolved {
        let (version, sdkWon) = lower(deviceOS, sdkVersion)
        let minOS = format(version)
        let source: Source = sdkWon ? .sdk : (platform == .simulator ? .simulator : .thisDevice)
        return Resolved(minOS: minOS, sdkVersion: sdkVersion.flatMap(parse).map(format) ?? minOS, source: source)
    }

    private typealias Version = (major: Int, minor: Int)

    private static func lower(_ device: OperatingSystemVersion, _ sdk: String?) -> (version: Version, sdkWon: Bool) {
        let d: Version = (device.majorVersion, device.minorVersion)
        guard let s = sdk.flatMap(parse), (s.major, s.minor) < (d.major, d.minor) else { return (d, false) }
        return (s, true)
    }

    /// Numeric `major[.minor[.patch]]`, so 27.10 sorts above 27.9.
    private static func parse(_ text: String) -> Version? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard let major = parts.first, let major, parts.allSatisfy({ $0 != nil }) else { return nil }
        return (major, parts.count > 1 ? parts[1]! : 0)
    }

    private static func format(_ v: Version) -> String { "\(v.major).\(v.minor)" }
}
