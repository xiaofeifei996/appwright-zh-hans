import Foundation

/// What each release added, shown once on the first launch of a build that has an entry, and kept in Settings.
public enum WhatsNew {
    public struct Feature: Equatable, Sendable {
        /// An SF Symbol name.
        public let symbol: String
        public let title: String
        public let detail: String

        public init(symbol: String, title: String, detail: String) {
            self.symbol = symbol
            self.title = title
            self.detail = detail
        }
    }

    public struct Entry: Equatable, Sendable, Identifiable {
        /// The build number (`CURRENT_PROJECT_VERSION`); the marketing version stays at 1.0.
        public let build: Int
        /// The group header, e.g. "Version 1.0 (53)".
        public let title: String
        public let features: [Feature]

        public var id: Int { build }

        public init(build: Int, title: String, features: [Feature]) {
            self.build = build
            self.title = title
            self.features = features
        }
    }

    /// The last build without this feature. A person who updates from an older build with the welcome flow done has
    /// no saved state, and counts as having seen everything up to here.
    public static let baselineBuild = 52

    /// Hand-written entries, newest first, 1–4 features each. A build with no entry shows nothing.
    public static let entries: [Entry] = [
        Entry(build: 53, title: "Version 1.0 (53)", features: [
            Feature(symbol: "square.stack.3d.up", title: "Several iOS SDKs",
                    detail: "Install more than one iOS SDK and choose which one new projects use."),
            Feature(symbol: "slider.horizontal.3", title: "An SDK per project",
                    detail: "Each project keeps its SDK. Change it in the project's Build Settings."),
            Feature(symbol: "sparkles", title: "iOS 27.3",
                    detail: "The iOS 27.3 SDK is ready to download."),
        ]),
    ]
}
