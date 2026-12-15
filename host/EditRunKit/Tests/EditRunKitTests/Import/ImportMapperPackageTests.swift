import Testing
import Foundation
@testable import EditRunKit

@Suite struct ImportMapperPackageTests {
    private let app = "@main struct A {}"

    private func manifest(_ dependencies: String) -> String {
        """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(
            name: "R",
            dependencies: [
        \(dependencies)
            ],
            targets: [.executableTarget(name: "R")]
        )
        """
    }

    private func pinsV2(_ pins: [(location: String, state: String)]) -> String {
        let body = pins.map { #"{"identity":"x","kind":"remoteSourceControl","location":"\#($0.location)","state":{\#($0.state)}}"# }
        return #"{"originHash":"h","pins":[\#(body.joined(separator: ","))],"version":3}"#
    }

    private func map(_ files: [String: String]) throws -> ImportMapping {
        var all = files
        all["Sources/R/App.swift"] = app
        return try TreeFixture.map(TreeFixture.tree(all), name: "R")
    }

    @Test func pinsInsideAnXcodeProjectAreAdoptedExactly() throws {
        let resolved = pinsV2([("https://github.com/Apple/swift-collections.git", #""revision":"abc","version":"1.1.0""#),
                               ("https://github.com/a/b", #""revision":"def","version":"2.0.0""#)])
        let mapping = try map(["App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved": resolved])
        #expect(mapping.plan.packages == [
            PackageRequest(url: "https://github.com/apple/swift-collections", version: "exact: 1.1.0"),
            PackageRequest(url: "https://github.com/a/b", version: "exact: 2.0.0"),
        ])
        #expect(mapping.report.packageCount == 2)
    }

    @Test func versionOnePinsAreRead() throws {
        let resolved = #"{"object":{"pins":[{"package":"B","repositoryURL":"https://github.com/a/b.git","state":{"branch":null,"revision":"r","version":"1.2.3"}}]},"version":1}"#
        let mapping = try map(["Package.resolved": resolved])
        #expect(mapping.plan.packages == [PackageRequest(url: "https://github.com/a/b", version: "exact: 1.2.3")])
    }

    @Test func aManifestOnlyRepoUsesItsRequirements() throws {
        let mapping = try map(["Package.swift": manifest("""
                .package(url: "https://github.com/a/b.git", from: "1.2.0"),
                .package(url: "https://github.com/a/c.git", exact: "0.3.1"),
        """)])
        #expect(mapping.plan.packages == [
            PackageRequest(url: "https://github.com/a/b", version: "from: 1.2.0"),
            PackageRequest(url: "https://github.com/a/c", version: "exact: 0.3.1"),
        ])
    }

    @Test func aParsedManifestAdoptsOnlyItsDirectDependenciesAtTheirPins() throws {
        let mapping = try map([
            "Package.swift": manifest(#"        .package(url: "https://github.com/a/b.git", from: "1.0.0"),"#),
            "Package.resolved": pinsV2([("https://github.com/a/b.git", #""revision":"r","version":"1.4.2""#),
                                        ("https://github.com/a/transitive", #""revision":"t","version":"9.0.0""#)]),
        ])
        #expect(mapping.plan.packages == [PackageRequest(url: "https://github.com/a/b", version: "exact: 1.4.2")])
    }

    @Test func aNonGitHubDependencyIsReported() throws {
        let mapping = try map(["Package.swift": manifest(#"        .package(url: "https://gitlab.com/a/b.git", from: "1.0.0"),"#)])
        #expect(mapping.plan.packages.isEmpty)
        #expect(mapping.report.warnings.contains(.packageNotOnGitHub("https://gitlab.com/a/b.git")))
    }

    @Test func anUnparseableManifestIsReportedAndPinsAreUsed() throws {
        let mapping = try map([
            "Package.swift": "let package = Package(name: computeName())",
            "Package.resolved": pinsV2([("https://github.com/a/b", #""revision":"r","version":"1.0.0""#)]),
        ])
        #expect(mapping.report.warnings.contains { if case .packageManifestUnreadable = $0 { true } else { false } })
        #expect(mapping.plan.packages == [PackageRequest(url: "https://github.com/a/b", version: "exact: 1.0.0")])
    }

    @Test func aBranchPinIsReported() throws {
        let mapping = try map(["Package.resolved": pinsV2([("https://github.com/a/b", #""branch":"main","revision":"r""#)])])
        #expect(mapping.plan.packages.isEmpty)
        #expect(mapping.report.warnings.contains(.packageWithoutVersion("https://github.com/a/b")))
    }

    @Test func aBranchDependencyIsReported() throws {
        let mapping = try map(["Package.swift": manifest(#"        .package(url: "https://github.com/a/b.git", branch: "main"),"#)])
        #expect(mapping.plan.packages.isEmpty)
        #expect(mapping.report.warnings.contains(.packageWithoutVersion("https://github.com/a/b.git")))
    }
}
