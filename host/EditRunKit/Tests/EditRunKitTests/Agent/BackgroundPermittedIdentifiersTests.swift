import Foundation
import Testing
@testable import EditRunKit

/// BGTaskScheduler refuses an identifier the shipped Info.plist doesn't permit. Measured on the iOS 26.5 simulator with a
/// re-signed bundle ID: the plist entry has to be an exact identifier or `<running bundle id>.<...>.*`. A wildcard rooted
/// at the build ID (`studio.blackpaw.appwright.*`, `*`, `studio.blackpaw.*`) does not cover `<build id>.<team>.agent.…`.
/// So a store that appends a team ID is only covered for the team listed in the plist (the owner's); another team's
/// install gets register == false, which the coordinator reports as "Background not available" while the agent keeps
/// running in the foreground. SideStore, AltStore and AltSign never rewrite this key, so the plist can't be made
/// team-agnostic.
@Suite struct BackgroundPermittedIdentifiersTests {
    private static let buildBundleID = "studio.blackpaw.appwright"
    private static let ownerTeamID = "52M9C6892K"
    private static let infoPlistURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")

    private func permittedPatterns() throws -> [String] {
        let data = try Data(contentsOf: Self.infoPlistURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let raw = try #require(plist["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        return raw.map {
            $0.replacingOccurrences(of: "$(PRODUCT_BUNDLE_IDENTIFIER)", with: Self.buildBundleID)
                .replacingOccurrences(of: "$(SIGNING_TEAM_ID)", with: Self.ownerTeamID)
        }
    }

    /// The simulator's rule: exact, or a trailing `.*` whose root is inside the running bundle ID's namespace.
    private func isPermitted(_ identifier: String, runningBundleID: String, by patterns: [String]) -> Bool {
        patterns.contains { pattern in
            guard pattern.hasSuffix(".*") else { return identifier == pattern }
            let root = String(pattern.dropLast())
            return root.hasPrefix(runningBundleID + ".") && identifier.hasPrefix(root)
        }
    }

    @Test(arguments: [
        Self.buildBundleID,                                // a build, or a store that leaves the ID alone
        "\(Self.buildBundleID).\(Self.ownerTeamID)",       // the owner's own SideStore or AltStore install
    ])
    func theBuildAndTheOwnersReSignedInstallGetAPermittedTaskIdentifier(bundleID: String) throws {
        let patterns = try permittedPatterns()
        let identifier = "\(BackgroundIdentifiers.prefix(bundleID: bundleID))p0123abcd.1"

        #expect(isPermitted(identifier, runningBundleID: bundleID, by: patterns), "\(identifier) is not covered by \(patterns)")
    }
}
