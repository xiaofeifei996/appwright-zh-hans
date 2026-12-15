import Foundation
import Testing
@testable import EditRunKit

/// Releases kept in memory: `identity -> tag -> files`. Archives are built on request; requests are counted.
private final class ScriptedSource: PackageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var releases: [String: [String: [String: String]]] = [:]
    private var requests: [String] = []

    func publish(_ id: String, _ tag: String, _ files: [String: String]) { lock.lock(); releases[id, default: [:]][tag] = files; lock.unlock() }
    var archiveRequests: [String] { lock.lock(); defer { lock.unlock() }; return requests }

    func tags(of identity: PackageIdentity) async throws -> [PackageTag] {
        let found = snapshot(identity.id)
        guard !found.isEmpty else { throw PackageSourceError.notFound(identity) }
        return found.keys.compactMap { name in SemanticVersion(tag: name).map { PackageTag(name: name, version: $0, commit: nil) } }
    }

    func archive(of identity: PackageIdentity, tag: PackageTag, to file: URL) async throws {
        guard let files = snapshot(identity.id)[tag.name] else { throw PackageSourceError.notFound(identity) }
        record("\(identity.id)@\(tag.name)")
        try Data(FakePackageSource.archive(files, root: "\(identity.repo)-\(tag.name)")).write(to: file)
    }

    private func snapshot(_ id: String) -> [String: [String: String]] { lock.lock(); defer { lock.unlock() }; return releases[id] ?? [:] }
    private func record(_ line: String) { lock.lock(); requests.append(line); lock.unlock() }
}

private let mitLicense = "MIT License\n\nCopyright (c) 2026\n"

/// A one-library package named `name` whose product and target are `product`.
private func library(_ name: String, product: String? = nil, extraTarget: String = "", dependencies: String = "",
                     targetDependencies: String = "", extraFiles: [String: String] = [:]) -> [String: String] {
    let product = product ?? name
    return ["Package.swift": """
            // swift-tools-version:5.9
            import PackageDescription
            let package = Package(name: "\(name)", products: [.library(name: "\(product)", targets: ["\(product)"])],
              dependencies: [\(dependencies)],
              targets: [.target(name: "\(product)"\(targetDependencies))\(extraTarget)])
            """,
            "Sources/\(product)/\(product).swift": "public let value = 1\n", "LICENSE": mitLicense].merging(extraFiles) { $1 }
}

private struct Fixture {
    let projectDirectory: URL
    let source = ScriptedSource()
    let manager: PackageManager

    init() throws {
        let root = try makeScratchDirectory()
        projectDirectory = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        manager = PackageManager(projectDirectory: projectDirectory, source: source,
                                 store: PackageSourceStore(root: root.appendingPathComponent("Packages")))
    }

    func resolved() throws -> PackagesResolved { try PackagesResolved.load(from: projectDirectory) }
}

private final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [PackageProgress] = []
    func add(_ p: PackageProgress) { lock.lock(); all.append(p); lock.unlock() }
    var events: [PackageProgress] { lock.lock(); defer { lock.unlock() }; return all }
}

@Suite struct PackageManagerTests {
    @Test func addingWithoutAVersionUsesTheNewestReleaseAndRecordsAFromRequirement() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit"))
        f.source.publish("o/kit", "1.2.0", library("Kit"))
        let added = try await f.manager.add(url: "https://github.com/o/Kit", version: nil)
        #expect(added.name == "Kit" && added.tag == "1.2.0" && added.license == "MIT")
        #expect(added.products == ["Kit"])
        #expect(try f.resolved().requirement(for: "https://github.com/o/kit")?.version == "from: 1.2.0")
        #expect(try await f.manager.list().map(\.name) == ["Kit"])
    }

    @Test func anExplicitVersionIsHonoured() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit"))
        f.source.publish("o/kit", "1.2.0", library("Kit"))
        let added = try await f.manager.add(url: "https://github.com/o/kit", version: "exact: 1.0.0")
        #expect(added.tag == "1.0.0")
    }

    @Test func aMalformedVersionAndANonGitHubURLAreRejectedBeforeAnyDownload() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit"))
        await #expect(throws: PackageManagerError.self) { try await f.manager.add(url: "https://github.com/o/kit", version: "newest please") }
        await #expect(throws: PackageManagerError.self) { try await f.manager.add(url: "https://gitlab.com/o/kit", version: nil) }
        #expect(f.source.archiveRequests.isEmpty)
    }

    @Test func aPackageThatCannotBeBuiltIsRejectedWithTheReasonAndLeavesNoTrace() async throws {
        let f = try Fixture()
        f.source.publish("o/native", "1.0.0", library("Native", extraFiles: ["Sources/Native/n.m": "int x;"]))
        do { _ = try await f.manager.add(url: "https://github.com/o/native", version: nil); Issue.record("added") }
        catch let error as PackageManagerError { #expect(error.message.contains("Objective-C")) }
        #expect(try f.resolved().pins.isEmpty)
        #expect(try await f.manager.list().isEmpty)
    }

    @Test func dependenciesAreResolvedAndListedButOnlyTheRootIsRemovable() async throws {
        let f = try Fixture()
        f.source.publish("o/tally", "1.1.0", library("Tally"))
        f.source.publish("o/word", "1.0.0", library("Word", dependencies: #".package(url: "https://github.com/o/Tally", from: "1.0.0")"#,
                                                    targetDependencies: #", dependencies: [.product(name: "Tally", package: "Tally")]"#))
        _ = try await f.manager.add(url: "https://github.com/o/word", version: nil)
        let all = try await f.manager.list()
        #expect(all.map(\.name) == ["Word", "Tally"])
        #expect(all.map(\.isRoot) == [true, false])
        await #expect(throws: PackageManagerError.self) { try await f.manager.remove(name: "Tally") }
        try await f.manager.remove(name: "Word")
        #expect(try f.resolved().pins.isEmpty && f.resolved().isEmpty)
    }

    @Test func removingUsesNoNetworkAndNamesMatchLoosely() async throws {
        let f = try Fixture()
        f.source.publish("o/swift-kit", "1.0.0", library("SwiftKit"))
        _ = try await f.manager.add(url: "https://github.com/o/swift-kit", version: nil)
        let before = f.source.archiveRequests.count
        try await f.manager.remove(name: "swift-kit")
        #expect(f.source.archiveRequests.count == before)
        await #expect(throws: PackageManagerError.self) { try await f.manager.remove(name: "swift-kit") }
    }

    @Test func updatePicksANewerTagWithinTheRequirementOnly() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit"))
        f.source.publish("o/pinned", "1.0.0", library("Pinned"))
        _ = try await f.manager.add(url: "https://github.com/o/kit", version: "from: 1.0.0")
        _ = try await f.manager.add(url: "https://github.com/o/pinned", version: "exact: 1.0.0")
        f.source.publish("o/kit", "1.4.0", library("Kit"))
        f.source.publish("o/kit", "2.0.0", library("Kit"))
        f.source.publish("o/pinned", "1.5.0", library("Pinned"))
        let updated = try await f.manager.update()
        #expect(Dictionary(uniqueKeysWithValues: updated.map { ($0.name, $0.tag) }) == ["Kit": "1.4.0", "Pinned": "1.0.0"])
    }

    @Test func progressReportsResolvingThenEachDownloadAndCheck() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit"))
        let progress = Progress()
        _ = try await f.manager.add(url: "https://github.com/o/kit", version: nil, progress: progress.add)
        #expect(progress.events.first == .resolving)
        #expect(progress.events.contains(.downloading("o/kit")))
        #expect(progress.events.contains(.checking("o/kit")))
        let down = progress.events.firstIndex(of: .downloading("o/kit"))!, check = progress.events.firstIndex(of: .checking("o/kit"))!
        #expect(down < check)
    }

    @Test func aPackageAlreadyOnDiskIsNotDownloadedAgain() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit"))
        _ = try await f.manager.add(url: "https://github.com/o/kit", version: nil)
        _ = try await f.manager.add(url: "https://github.com/o/kit", version: "from: 1.0.0")
        #expect(f.source.archiveRequests == ["o/kit@1.0.0"])
        #expect(try f.resolved().requirements.count == 1, "adding again replaces the requirement")
    }

    @Test func listShowsWhichProductsTheAppImports() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit", product: "KitCore",
                                                   extraTarget: #", .target(name: "Extras")"#,
                                                   extraFiles: ["Sources/Extras/e.swift": "public let e = 1\n"]))
        _ = try await f.manager.add(url: "https://github.com/o/kit", version: nil)
        #expect(try await f.manager.list(imports: ["SwiftUI"]).first?.usedProducts == [])
        #expect(try await f.manager.list(imports: ["KitCore", "SwiftUI"]).first?.usedProducts == ["KitCore"])
    }

    @Test func listNamesTheModulesToImportWhichCanDifferFromTheProductName() async throws {
        let f = try Fixture()
        f.source.publish("o/tally", "1.0.0", ["Package.swift": """
            // swift-tools-version:5.9
            import PackageDescription
            let package = Package(name: "TallyKit", products: [.library(name: "TallyKit", targets: ["TallyCore", "TallyExtras"])],
              targets: [.target(name: "TallyCore"), .target(name: "TallyExtras", dependencies: ["TallyCore"])])
            """, "Sources/TallyCore/a.swift": "public let a = 1\n", "Sources/TallyExtras/b.swift": "public let b = 1\n"])
        let added = try await f.manager.add(url: "https://github.com/o/tally", version: nil)
        #expect(added.products == ["TallyKit"])
        #expect(added.modules == ["TallyCore", "TallyExtras"])
    }

    @Test func aFailedAddKeepsTheEarlierPackagesIntact() async throws {
        let f = try Fixture()
        f.source.publish("o/kit", "1.0.0", library("Kit"))
        _ = try await f.manager.add(url: "https://github.com/o/kit", version: nil)
        await #expect(throws: PackageManagerError.self) { try await f.manager.add(url: "https://github.com/o/missing", version: nil) }
        #expect(try await f.manager.list().map(\.name) == ["Kit"])
    }

    @Test func aDamagedPackagesFileSaysSoInsteadOfLosingIt() async throws {
        let f = try Fixture()
        try Data("{not json".utf8).write(to: f.projectDirectory.appendingPathComponent(PackagesResolved.fileName))
        do { _ = try await f.manager.list(); Issue.record("listed") }
        catch let error as PackageManagerError { #expect(error.message.contains("damaged")) }
    }
}
