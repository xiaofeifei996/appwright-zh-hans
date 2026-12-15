import Foundation
import Testing
@testable import EditRunKit

private func v(_ text: String) -> SemanticVersion { SemanticVersion(tag: text)! }
private func id(_ repo: String) -> PackageIdentity { PackageIdentity(owner: "o", repo: repo) }
private func url(_ repo: String) -> String { "https://github.com/o/\(repo.lowercased())" }

/// A universe of packages: tags per repo, and per (repo, tag) what the inspection says.
private final class Universe: PackageInspecting, @unchecked Sendable {
    struct Spec {
        var deps: [(repo: String, requirement: VersionRequirement)] = []
        var unusable: [String: String] = [:]
        var products: [String] = ["Lib"]
    }
    var tagsByRepo: [String: [String]] = [:]
    var specs: [String: Spec] = [:]          // "repo@tag"
    private let lock = NSLock()
    private(set) var inspected: [String] = []

    func add(_ repo: String, _ tag: String, deps: [(String, VersionRequirement)] = [], unusable: [String: String] = [:]) {
        tagsByRepo[repo.lowercased(), default: []].append(tag)
        specs["\(repo.lowercased())@\(tag)"] = Spec(deps: deps.map { (repo: $0.0, requirement: $0.1) }, unusable: unusable)
    }

    func tags(of identity: PackageIdentity) async throws -> [PackageTag] {
        guard let names = tagsByRepo[identity.repo] else { throw PackageSourceError.notFound(identity) }
        return names.map { PackageTag(name: $0, version: v($0), commit: "c-\(identity.repo)-\($0)") }
    }

    func inspect(_ identity: PackageIdentity, tag: PackageTag) async throws -> PackageInspection {
        lock.lock(); inspected.append("\(identity.repo)@\(tag.name)"); lock.unlock()
        let spec = specs["\(identity.repo)@\(tag.name)"]!
        let dependencies = spec.deps.map { dep in
            PackageManifest.Dependency(url: "https://github.com/o/\(dep.repo).git", requirement: .versions(dep.requirement))
        }
        let manifest = PackageManifest(name: identity.repo, toolsVersion: v("5.9.0"), defaultLocalization: nil, products: [], dependencies: dependencies, targets: [], languageMode: nil)
        return PackageInspection(manifest: manifest, usableProducts: spec.products.filter { spec.unusable[$0] == nil },
                                 unusableProducts: spec.unusable,
                                 external: spec.deps.map { ExternalDependency(product: "Lib", package: $0.repo) })
    }
}

private func resolve(_ universe: Universe, _ roots: [(String, VersionRequirement)]) async throws -> PackageResolution {
    try await PackageResolver(inspector: universe).resolve(
        roots: roots.map { PackageResolver.Root(identity: id($0.0), requirement: $0.1) })
}

@Suite struct PackageResolverTests {
    @Test func resolvesTransitivelyToTheNewestSatisfyingTags() async throws {
        let u = Universe()
        u.add("TallyKit", "1.0.0"); u.add("TallyKit", "1.1.0"); u.add("TallyKit", "2.0.0")
        u.add("WordKit", "1.0.0", deps: [("TallyKit", .upToNextMajor(from: v("1.0.0")))])
        let r = try await resolve(u, [("WordKit", .upToNextMajor(from: v("1.0.0")))])
        #expect(r.pins.map { "\($0.identity.repo)@\($0.tag.name)" } == ["wordkit@1.0.0", "tallykit@1.1.0"])
        #expect(r.pins[1].tag.commit == "c-tallykit-1.1.0")
    }

    @Test func aLaterRequirementNarrowsAnEarlierPick() async throws {
        let u = Universe()
        for t in ["1.0.0", "1.1.0", "1.2.0"] { u.add("C", t) }
        u.add("A", "1.0.0", deps: [("C", .upToNextMajor(from: v("1.0.0")))])
        u.add("B", "1.0.0", deps: [("C", .exact(v("1.1.0")))])
        let r = try await resolve(u, [("A", .upToNextMajor(from: v("1.0.0"))), ("B", .upToNextMajor(from: v("1.0.0")))])
        #expect(r.pins.first { $0.identity.repo == "c" }?.tag.name == "1.1.0")
    }

    @Test func aRepickDropsTheDependenciesOfTheOldPick() async throws {
        let u = Universe()
        u.add("D", "1.0.0")
        u.add("A", "1.0.0")                                              // old A has no dependency
        u.add("A", "1.1.0", deps: [("D", .upToNextMajor(from: v("1.0.0")))])  // new A needs D
        u.add("B", "1.0.0", deps: [("A", .exact(v("1.0.0")))])           // B forces the old A
        let r = try await resolve(u, [("A", .upToNextMajor(from: v("1.0.0"))), ("B", .upToNextMajor(from: v("1.0.0")))])
        #expect(Set(r.pins.map(\.identity.repo)) == ["a", "b"], "D is no longer reachable")
        #expect(r.pins.first { $0.identity.repo == "a" }?.tag.name == "1.0.0")
    }

    @Test func aConflictNamesBothRequirersAndRanges() async {
        let u = Universe()
        u.add("C", "1.0.0"); u.add("C", "2.0.0")
        u.add("A", "1.0.0", deps: [("C", .upToNextMajor(from: v("1.0.0")))])
        u.add("B", "1.0.0", deps: [("C", .upToNextMajor(from: v("2.0.0")))])
        do { _ = try await resolve(u, [("A", .any), ("B", .any)]); Issue.record("resolved") }
        catch let error as PackageResolverError {
            let message = error.message
            #expect(message.contains("o/c") && message.contains("a needs") && message.contains("b needs"))
            #expect(message.contains("1.0.0 ..< 2.0.0") && message.contains("2.0.0 ..< 3.0.0"), Comment(rawValue: message))
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test func noMatchingTagReportsTheRequirementAndWhatExists() async {
        let u = Universe()
        u.add("A", "1.0.0"); u.add("A", "1.1.0")
        do { _ = try await resolve(u, [("A", .upToNextMajor(from: v("3.0.0")))]); Issue.record("resolved") }
        catch let error as PackageResolverError {
            #expect(error.message.contains("3.0.0 ..< 4.0.0") && error.message.contains("1.1.0"), Comment(rawValue: error.message))
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test func moreThanTwentyPackagesIsAnError() async {
        let u = Universe()
        for i in 0..<21 { u.add("P\(i)", "1.0.0", deps: i < 20 ? [("P\(i + 1)", .any)] : []) }
        await #expect(throws: PackageResolverError.tooManyPackages) { try await resolve(u, [("P0", .any)]) }
    }

    @Test func exactlyTwentyIsFine() async throws {
        let u = Universe()
        for i in 0..<20 { u.add("P\(i)", "1.0.0", deps: i < 19 ? [("P\(i + 1)", .any)] : []) }
        #expect(try await resolve(u, [("P0", .any)]).pins.count == 20)
    }

    @Test func unsupportedRequirementsAndNonGitHubDependenciesFail() async {
        let u = Universe()
        u.add("A", "1.0.0")
        let branchy = BranchyInspector(base: u, dependency: .init(url: "https://github.com/o/B", requirement: .unsupported("it needs a branch")))
        await #expect(throws: PackageResolverError.self) {
            try await PackageResolver(inspector: branchy).resolve(roots: [.init(identity: id("A"), requirement: .any)])
        }
        let foreign = BranchyInspector(base: u, dependency: .init(url: "https://gitlab.com/o/B", requirement: .versions(.any)))
        do { _ = try await PackageResolver(inspector: foreign).resolve(roots: [.init(identity: id("A"), requirement: .any)]); Issue.record("resolved") }
        catch let error as PackageResolverError { #expect(error.message.contains("gitlab.com")) }
        catch { Issue.record("wrong error") }
    }

    @Test func aRootWithNoUsableProductFailsWithTheFirstReason() async {
        let u = Universe()
        u.add("C", "1.0.0", unusable: ["Lib": "CKit can't be built: it has C code"])
        do { _ = try await resolve(u, [("C", .any)]); Issue.record("resolved") }
        catch let error as PackageResolverError { #expect(error.message.contains("it has C code")) }
        catch { Issue.record("wrong error") }
    }

    @Test func aDependencyProductThatCantBuildFailsTheResolution() async {
        let u = Universe()
        u.add("Bad", "1.0.0", unusable: ["Lib": "Bad can't be built: it has C code"])
        u.add("A", "1.0.0", deps: [("Bad", .any)])
        do { _ = try await resolve(u, [("A", .any)]); Issue.record("resolved") }
        catch let error as PackageResolverError { #expect(error.message.contains("o/a") && error.message.contains("it has C code"), Comment(rawValue: error.message)) }
        catch { Issue.record("wrong error") }
    }

    @Test func dependencyCyclesTerminate() async throws {
        let u = Universe()
        u.add("A", "1.0.0", deps: [("B", .any)]); u.add("B", "1.0.0", deps: [("A", .any)])
        #expect(try await resolve(u, [("A", .any)]).pins.count == 2)
    }

    @Test func aMissingRepositoryPropagates() async {
        let u = Universe()
        await #expect(throws: PackageSourceError.self) { try await resolve(u, [("Ghost", .any)]) }
    }

    @Test func pinsRecordWhichPackagesTheyUse() async throws {
        let u = Universe()
        u.add("T", "1.0.0"); u.add("W", "1.0.0", deps: [("T", .any)])
        let r = try await resolve(u, [("W", .any)])
        #expect(r.pins[0].dependencies == [id("T")] && r.pins[1].dependencies.isEmpty)
        #expect(r.pins[0].products == ["Lib"])
    }
}

/// Wraps a universe, replacing every manifest's dependency list with one fixed dependency.
private struct BranchyInspector: PackageInspecting {
    let base: Universe
    let dependency: PackageManifest.Dependency
    func tags(of identity: PackageIdentity) async throws -> [PackageTag] { try await base.tags(of: identity) }
    func inspect(_ identity: PackageIdentity, tag: PackageTag) async throws -> PackageInspection {
        let inner = try await base.inspect(identity, tag: tag)
        let manifest = PackageManifest(name: inner.manifest.name, toolsVersion: inner.manifest.toolsVersion, defaultLocalization: nil, products: [], dependencies: [dependency], targets: [], languageMode: nil)
        return PackageInspection(manifest: manifest, usableProducts: ["Lib"], unusableProducts: [:], external: [ExternalDependency(product: "Lib", package: "B")])
    }
}

@Suite struct PackagesResolvedTests {
    private func sample() -> PackagesResolved {
        PackagesResolved(
            requirements: [.init(url: url("WordKit"), version: "from: 1.0.0")],
            pins: [.init(url: url("WordKit"), tag: "1.0.0", commit: "abc", dependencies: [url("TallyKit")], products: ["WordKit"]),
                   .init(url: url("TallyKit"), tag: "v1.1.0", commit: nil, dependencies: [], products: ["TallyKit"])])
    }

    @Test func roundTripsThroughTheProjectDirectory() throws {
        let dir = try makeScratchDirectory()
        try sample().save(to: dir)
        #expect(try PackagesResolved.load(from: dir) == sample())
        let text = try String(contentsOf: dir.appendingPathComponent("Packages.resolved"), encoding: .utf8)
        #expect(text.contains("\"version\" : 1"))
    }

    @Test func aMissingFileMeansNoPackages() throws {
        let loaded = try PackagesResolved.load(from: try makeScratchDirectory())
        #expect(loaded.isEmpty && loaded.pins.isEmpty)
    }

    @Test func savingAnEmptySetRemovesTheFile() throws {
        let dir = try makeScratchDirectory()
        try sample().save(to: dir)
        try PackagesResolved().save(to: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("Packages.resolved").path))
    }

    @Test func aDamagedOrNewerFileIsAnError() throws {
        let dir = try makeScratchDirectory()
        try "{ not json".write(to: dir.appendingPathComponent("Packages.resolved"), atomically: true, encoding: .utf8)
        #expect(throws: PackagesResolvedError.self) { try PackagesResolved.load(from: dir) }
        try "{\"version\": 2, \"requirements\": [], \"pins\": []}".write(to: dir.appendingPathComponent("Packages.resolved"), atomically: true, encoding: .utf8)
        #expect(throws: PackagesResolvedError.self) { try PackagesResolved.load(from: dir) }
    }

    @Test func removingARootDropsPinsNothingElseReaches() {
        var s = sample()
        s = PackagesResolved(requirements: s.requirements + [.init(url: url("Other"), version: "from: 1.0.0")],
                             pins: s.pins + [.init(url: url("Other"), tag: "1.0.0", commit: nil, dependencies: [url("TallyKit")], products: ["Other"])])
        let afterOther = s.removing(url("Other"))
        #expect(afterOther.pins.map(\.url) == [url("WordKit"), url("TallyKit")], "TallyKit is still reached through WordKit")
        let afterWord = afterOther.removing(url("WordKit"))
        #expect(afterWord.isEmpty && afterWord.pins.isEmpty)
        #expect(s.removing(url("TallyKit")) == s, "removing something that is not a root changes nothing")
    }

    @Test func absorbingAResolutionReplacesPinsAndKeepsOtherRoots() {
        let resolution = PackageResolution(pins: [
            .init(identity: id("WordKit"), tag: PackageTag(name: "1.0.1", version: v("1.0.1"), commit: "new"), dependencies: [], products: ["WordKit"]),
        ])
        let merged = sample().absorbing(resolution, root: url("WordKit"), requirement: .upToNextMajor(from: v("1.0.0")))
        #expect(merged.requirements == [.init(url: url("WordKit"), version: "from: 1.0.0")])
        #expect(merged.pin(for: url("WordKit"))?.tag == "1.0.1")
    }
}
