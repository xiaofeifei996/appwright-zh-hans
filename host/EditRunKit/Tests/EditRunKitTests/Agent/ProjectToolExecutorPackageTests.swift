import Foundation
import Testing
@testable import EditRunKit

private struct NoBuilder: AgentBuilding { func build(projectID: UUID) async -> AgentBuildResult { .succeeded } }

func installedPackage(_ name: String, tag: String = "1.0.0", license: String? = "MIT", products: [String]? = nil,
                      modules: [String]? = nil, isRoot: Bool = true) -> InstalledPackage {
    InstalledPackage(name: name, url: "https://github.com/o/\(name.lowercased())", tag: tag, license: license,
                     products: products ?? [name], usedProducts: [], modules: modules ?? [name], isRoot: isRoot,
                     requirement: isRoot ? "from: \(tag)" : nil)
}

final class FakePackages: AgentPackageManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [InstalledPackage] = []
    private var requests: [String] = []
    var addResult: Result<InstalledPackage, PackageManagerError> = .success(installedPackage("WordKit"))
    var removeFailure: PackageManagerError?

    init(installed: [InstalledPackage] = []) { all = installed }
    var added: [String] { lock.withLock { requests } }

    func add(url: String, version: String?, progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> InstalledPackage {
        lock.withLock { requests.append(url + (version.map { " \($0)" } ?? "")) }
        let package = try addResult.get()
        lock.withLock { all.append(package) }
        return package
    }

    func remove(name: String) async throws {
        if let removeFailure { throw removeFailure }
        lock.withLock { all.removeAll { $0.name == name } }
    }

    func list(imports: Set<String>) async throws -> [InstalledPackage] { lock.withLock { all } }
}

private func makeExecutor(packages: (any AgentPackageManaging)?) throws -> ProjectToolExecutor {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ToolExecPkg-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    return ProjectToolExecutor(store: store, projectID: project.id, builder: NoBuilder(), isKnownSymbol: { _ in true }, packages: packages)
}

@Suite struct ProjectToolExecutorPackageTests {
    @Test func addPackageReportsNameTagLicenseAndHowToImportIt() async throws {
        let fake = FakePackages()
        fake.addResult = .success(installedPackage("TallyKit", tag: "1.1.0", license: "Apache 2.0", modules: ["TallyCore"]))
        let out = try await makeExecutor(packages: fake).run(.addPackage(url: "https://github.com/o/tallykit", version: "from: 1.0.0"))
        #expect(!out.isError)
        #expect(out.text.contains("TallyKit") && out.text.contains("1.1.0") && out.text.contains("Apache 2.0"))
        #expect(out.text.contains("import TallyCore"))
        #expect(fake.added == ["https://github.com/o/tallykit from: 1.0.0"])
        guard case .addedPackage(let package, let project) = out.effect else { Issue.record("effect \(out.effect)"); return }
        #expect(package.name == "TallyKit" && project.map(\.name) == ["TallyKit"])
    }

    @Test func aRejectedPackageIsAnErrorCarryingTheReason() async throws {
        let fake = FakePackages()
        fake.addResult = .failure(PackageManagerError("Native can't be built: it has C, C++ or Objective-C code."))
        let out = try await makeExecutor(packages: fake).run(.addPackage(url: "https://github.com/o/native", version: nil))
        #expect(out.isError)
        #expect(out.text.contains("Objective-C"))
        #expect(out.effect == .none)
    }

    @Test func withoutAManagerPackagesAreUnavailable() async throws {
        let out = try await makeExecutor(packages: nil).run(.addPackage(url: "https://github.com/o/k", version: nil))
        #expect(out.isError && out.text.contains("aren't available"))
        let removed = try await makeExecutor(packages: nil).run(.removePackage(name: "k"))
        #expect(removed.isError)
    }

    @Test func removePackageReportsWhatIsLeft() async throws {
        let fake = FakePackages(installed: [installedPackage("WordKit"), installedPackage("TallyKit", isRoot: false)])
        let out = try await makeExecutor(packages: fake).run(.removePackage(name: "WordKit"))
        #expect(!out.isError && out.text.contains("WordKit"))
        guard case .removedPackage(let name, let project) = out.effect else { Issue.record("effect \(out.effect)"); return }
        #expect(name == "WordKit" && project.map(\.name) == ["TallyKit"])
        let failing = FakePackages()
        failing.removeFailure = PackageManagerError("There's no package named X.")
        let failed = try await makeExecutor(packages: failing).run(.removePackage(name: "X"))
        #expect(failed.isError && failed.text.contains("no package"))
    }

    @Test func listFilesHasAPackagesSectionOrSaysNone() async throws {
        let none = try await makeExecutor(packages: FakePackages()).run(.listFiles)
        #expect(none.text.contains("Packages: (none)"))
        let unavailable = try await makeExecutor(packages: nil).run(.listFiles)
        #expect(unavailable.text.contains("Packages: (none)"))
        let some = try await makeExecutor(packages: FakePackages(installed: [
            installedPackage("swift-algorithms", tag: "1.2.1", license: "Apache 2.0", products: ["Algorithms"], modules: ["Algorithms"]),
            installedPackage("TallyKit", isRoot: false)])).run(.listFiles)
        #expect(some.text.contains("Packages:\n- swift-algorithms 1.2.1 (Apache 2.0), products: Algorithms, import: Algorithms"))
        #expect(!some.text.contains("TallyKit"), "dependencies can't be imported, so they aren't offered")
    }
}
