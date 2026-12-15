import Foundation

/// The SDK each toolchain build expects, and the sha256 of its index.
public enum SDKCatalog {
    public struct Pin: Equatable, Sendable {
        public let sdkName: String
        public let sdkVersion: String
        public let indexSHA256: String
        /// Bundled resource name (without ".json").
        public let resourceName: String

        public init(sdkName: String, sdkVersion: String, indexSHA256: String, resourceName: String) {
            self.sdkName = sdkName; self.sdkVersion = sdkVersion; self.indexSHA256 = indexSHA256; self.resourceName = resourceName
        }
    }

    /// The device SDKs this toolchain can read, newest first. One literal per version; the index
    /// automation adds entries (scripts/sdk-index/pins.py add), so keep each in this exact shape.
    public static let iphoneos: [Pin] = [
        Pin(sdkName: "iphoneos", sdkVersion: "27.3",
            indexSHA256: "10dcfe1270079fcac19bcdf2ccc79159dc0fde1e0cec00a1f839bc5a94b0f116",
            resourceName: "iphoneos-27.3"),
        Pin(sdkName: "iphoneos", sdkVersion: "27.2",
            indexSHA256: "340309026235772f644e24ea68c282059c2bbbbcc23e7fe6713134b20eed7bd6",
            resourceName: "iphoneos-27.2"),
    ]

    /// A set of pins. Constructed once by the app and injected, so DEBUG builds and tests can add entries.
    public struct Catalog: Sendable, Equatable {
        public let pins: [Pin]

        public init(pins: [Pin]) { self.pins = pins }

        public static let bundled = Catalog(pins: SDKCatalog.iphoneos)

        /// The pins of one SDK, newest version first.
        public func pins(sdkName: String) -> [Pin] {
            pins.filter { $0.sdkName == sdkName }
                .sorted { $0.sdkVersion.compare($1.sdkVersion, options: .numeric) == .orderedDescending }
        }

        public func pin(sdkName: String, version: String) -> Pin? {
            pins.first { $0.sdkName == sdkName && $0.sdkVersion == version }
        }

        public func newest(sdkName: String) -> Pin? { pins(sdkName: sdkName).first }
    }

    /// Lookups in the bundled catalog.
    public static func pin(sdkName: String, version: String) -> Pin? { Catalog.bundled.pin(sdkName: sdkName, version: version) }
    public static func newest(sdkName: String) -> Pin? { Catalog.bundled.newest(sdkName: sdkName) }

    /// Where a published copy of the index lives. Nil until public hosting is decided; the
    /// bundled copy is enough to ship.
    public static let remoteIndexURL: URL? = nil
}
