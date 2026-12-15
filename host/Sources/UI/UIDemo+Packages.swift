import EditRunKit
import Foundation

/// The Packages sheet's screenshot scenes: a fake manager and a model seeded into each state.
enum PackagesDemo {
    case empty, list, adding, error

    static let algorithms = InstalledPackage(
        name: "swift-algorithms", url: "https://github.com/apple/swift-algorithms", tag: "1.2.0", license: "Apache 2.0",
        products: ["Algorithms"], usedProducts: ["Algorithms"], modules: ["Algorithms"], isRoot: true, requirement: "from: 1.2.0")
    static let asyncAlgorithms = InstalledPackage(
        name: "swift-async-algorithms", url: "https://github.com/apple/swift-async-algorithms", tag: "1.0.4", license: "Apache 2.0",
        products: ["AsyncAlgorithms"], usedProducts: [], modules: ["AsyncAlgorithms"], isRoot: true, requirement: "from: 1.0.0")
    static let numerics = InstalledPackage(
        name: "swift-numerics", url: "https://github.com/apple/swift-numerics", tag: "1.0.2", license: "Apache 2.0",
        products: ["RealModule"], usedProducts: [], modules: ["RealModule"], isRoot: false, requirement: nil)

    @MainActor
    func model() -> PackagesModel {
        let packages = [Self.algorithms, Self.asyncAlgorithms, Self.numerics]
        let model = PackagesModel(manager: DemoPackages(packages: self == .empty ? [] : packages), imports: { ["Algorithms"] })
        switch self {
        case .empty: model.seed(packages: [])
        case .list: model.seed(packages: packages)
        case .adding:
            model.seed(packages: [Self.algorithms, Self.numerics], activity: .adding("Downloading apple/swift-async-algorithms…"),
                       draftURL: "https://github.com/apple/swift-async-algorithms", draftVersion: "from: 1.0.0", showsForm: true)
        case .error:
            model.seed(packages: [Self.algorithms, Self.numerics],
                       error: "swift-nio has nothing that can be built here: NIOCore can't be built: it has C, C++ or Objective-C code "
                           + "(only Swift packages work).",
                       draftURL: "https://github.com/apple/swift-nio", showsForm: true)
        }
        return model
    }
}

/// Lists a fixed set; the scenes never run an operation.
private struct DemoPackages: PackagesManaging {
    let packages: [InstalledPackage]
    func list(imports: Set<String>) async throws -> [InstalledPackage] { packages }
    func add(url: String, version: String?, progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> InstalledPackage {
        throw PackageManagerError("Not available in this scene.")
    }
    func remove(name: String) async throws {}
    func update(progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> [InstalledPackage] { packages }
}
