import Testing
import Foundation
@testable import EditRunKit

/// Serves `o/good` at 1.0.0; every other package is not found.
private final class OnePackageSource: PackageSource, @unchecked Sendable {
    func tags(of identity: PackageIdentity) async throws -> [PackageTag] {
        guard identity.id == "o/good" else { throw PackageSourceError.notFound(identity) }
        return [PackageTag(name: "1.0.0", version: SemanticVersion(tag: "1.0.0")!, commit: nil)]
    }

    func archive(of identity: PackageIdentity, tag: PackageTag, to file: URL) async throws {
        guard identity.id == "o/good" else { throw PackageSourceError.notFound(identity) }
        let files = [
            "Package.swift": """
            // swift-tools-version:5.9
            import PackageDescription
            let package = Package(name: "Good", products: [.library(name: "Good", targets: ["Good"])],
              targets: [.target(name: "Good")])
            """,
            "Sources/Good/Good.swift": "public let value = 1\n",
            "LICENSE": "MIT License\n\nCopyright (c) 2026\n",
        ]
        try Data(FakePackageSource.archive(files, root: "good-1.0.0")).write(to: file)
    }
}

@Suite struct ImportPackageResolutionTests {
    @Test func eachPackageThatFailsBecomesAWarningAndTheRestArePinned() async throws {
        let fx = try ImportFixture(suite: "ImportPackageResolutionTests")
        defer { fx.cleanUp() }
        let tree = TreeFixture.tree([
            "Package.swift": """
            // swift-tools-version: 5.9
            import PackageDescription
            let package = Package(name: "R", dependencies: [
                .package(url: "https://github.com/o/good.git", exact: "1.0.0"),
                .package(url: "https://github.com/o/bad.git", from: "2.0.0"),
            ], targets: [.executableTarget(name: "R")])
            """,
            "Sources/R/App.swift": "@main struct A {}",
        ])
        let staged = try fx.importer.stage(try fx.mapping(tree), from: tree)
        let resolved = try await fx.importer.resolvePackages(
            staged, source: OnePackageSource(), store: PackageSourceStore(root: fx.base.appendingPathComponent("PackageCache")))
        #expect(resolved.report.packageCount == 1)
        let failures = resolved.report.warnings.filter { if case .packageFailed = $0 { true } else { false } }
        #expect(failures.count == 1)
        if case .packageFailed(let url, _) = failures.first { #expect(url == "https://github.com/o/bad") }
        guard case .created(let project) = try fx.importer.commitNew(resolved) else { Issue.record("expected created"); return }
        let pins = try PackagesResolved.load(from: fx.store.directory(project.id))
        #expect(pins.pins.map(\.url) == ["https://github.com/o/good"])
    }

    @Test func aPlanWithoutPackagesChangesNothing() async throws {
        let fx = try ImportFixture(suite: "ImportPackageResolutionTests")
        defer { fx.cleanUp() }
        let tree = TreeFixture.tree(["App.swift": "@main struct A {}"])
        let staged = try fx.importer.stage(try fx.mapping(tree), from: tree)
        let resolved = try await fx.importer.resolvePackages(
            staged, source: OnePackageSource(), store: PackageSourceStore(root: fx.base.appendingPathComponent("PackageCache")))
        #expect(resolved.report == staged.report)
        #expect(!FileManager.default.fileExists(atPath: staged.directory.appendingPathComponent("Packages.resolved").path))
    }
}
