import Foundation
import Testing
@testable import EditRunKit

private let env = BuildEnvironment(
    triple: "arm64-apple-ios\(testMinOS)", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
    pluginServerPath: "/fw/p.dylib", pluginPath: "/fw", linkPlatform: "2", minOS: testMinOS, sdkVersion: "18.0",
    clangRuntime: "/res/clang_rt.a", compilerID: "swiftlang-test")
private let cacheRoot = URL(fileURLWithPath: "/cache/PackageBuilds-sim")
private let swiftFile = "public let x = 1\n"

/// A package fixture: manifest text plus source files laid out under a scratch directory.
private func input(_ repo: String, tag: String = "1.0.0", manifest body: String, files: [String: String],
                   products: [String], dependencies: [String] = []) throws -> PackageBuildInput {
    let manifest = try PackageManifest.parse("// swift-tools-version:5.9\nimport PackageDescription\n\(body)")
    let version = SemanticVersion(tag: tag)!
    return PackageBuildInput(
        identity: PackageIdentity(owner: "o", repo: repo), tag: PackageTag(name: tag, version: version, commit: nil),
        directory: try makePackageTree(files), manifest: manifest, products: products,
        dependencies: dependencies.map { PackageIdentity(owner: "o", repo: $0) })
}

private func tally(tag: String = "1.0.0", flag: String = "") throws -> PackageBuildInput {
    try input("tallykit", tag: tag, manifest: """
    let package = Package(name: "TallyKit", products: [.library(name: "TallyKit", targets: ["TallyKit"])],
      targets: [.target(name: "TallyKit"\(flag))])
    """, files: ["Sources/TallyKit/T.swift": swiftFile], products: ["TallyKit"])
}

private func word() throws -> PackageBuildInput {
    try input("wordkit", manifest: """
    let package = Package(name: "WordKit",
      products: [.library(name: "WordKit", targets: ["WordKit"]), .library(name: "Spare", targets: ["Spare"])],
      dependencies: [.package(url: "https://github.com/o/TallyKit", from: "1.0.0")],
      targets: [.target(name: "WordKit", dependencies: ["WordCore", .product(name: "TallyKit", package: "TallyKit")]),
                .target(name: "WordCore"), .target(name: "Spare")])
    """, files: ["Sources/WordKit/W.swift": swiftFile, "Sources/WordCore/C.swift": swiftFile, "Sources/Spare/S.swift": swiftFile],
        products: ["WordKit", "Spare"], dependencies: ["tallykit"])
}

private func plan(_ imports: Set<String>, _ packages: [PackageBuildInput]) throws -> PackageBuildPlan {
    try PackageBuildPlan.make(imports: imports, packages: packages, env: env, cacheRoot: cacheRoot)
}

@Suite struct PackageBuildPlanTests {
    @Test func noImportsOfPackageModulesMeansNoSteps() throws {
        let p = try plan(["SwiftUI", "Foundation"], [tally(), word()])
        #expect(p.steps.isEmpty)
        #expect(p.isEmpty)
        #expect(p.appImportPaths.isEmpty && p.appClangFlags.isEmpty && p.objectPaths.isEmpty && p.digestSalt.isEmpty)
    }

    @Test func importedProductPullsItsTargetClosureAcrossPackagesDependenciesFirst() throws {
        let p = try plan(["WordKit"], [word(), tally()])
        #expect(p.steps.map(\.module) == ["WordCore", "TallyKit", "WordKit"])
        #expect(p.steps.map(\.package) == ["WordKit", "TallyKit", "WordKit"])
        let wordKit = p.steps[2]
        #expect(wordKit.importPaths == [p.steps[0].directory.path, p.steps[1].directory.path])
    }

    @Test func productsTheAppDoesNotImportAreNotPlanned() throws {
        let p = try plan(["TallyKit"], [word(), tally()])
        #expect(p.steps.map(\.module) == ["TallyKit"])
    }

    @Test func aTargetOutsideEveryLibraryProductCannotBeImported() throws {
        let p = try plan(["WordCore"], [word(), tally()])
        #expect(p.steps.isEmpty)
    }

    @Test func stepsLiveUnderTheirKeyInTheCacheRoot() throws {
        let step = try plan(["TallyKit"], [tally()]).steps[0]
        #expect(step.directory == cacheRoot.appendingPathComponent(step.key))
        #expect(step.moduleFile.lastPathComponent == "TallyKit.swiftmodule")
        #expect(step.objectFile.lastPathComponent == "TallyKit.o")
        #expect(step.marker.lastPathComponent == ".complete")
    }

    @Test func theAppImportsEveryModuleDirectoryAndLinksEveryObject() throws {
        let p = try plan(["WordKit"], [word(), tally()])
        #expect(p.appImportPaths == p.steps.map(\.directory.path))
        #expect(p.objectPaths == p.steps.map(\.objectFile.path))
        #expect(p.digestSalt == p.steps.map(\.key))
    }

    @Test func compileArgumentsEmitModuleAndObjectInOneCallInTheManifestsLanguageMode() throws {
        let step = try plan(["TallyKit"], [tally()]).steps[0]
        let args = try step.arguments(env: env)
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args[$0 + 1] } }
        #expect(value("-emit-module-path") == step.moduleFile.path)
        #expect(args.suffix(2) == ["-o", step.objectFile.path])
        #expect(value("-module-name") == "TallyKit")
        #expect(value("-swift-version") == "5")
    }

    @Test func swiftSettingsFlagsReachTheCompile() throws {
        let p = try plan(["TallyKit"], [tally(flag: #", swiftSettings: [.define("FANCY")]"#)])
        #expect(try p.steps[0].arguments(env: env).contains("-DFANCY"))
    }

    // MARK: cache keys

    @Test func keysAreStableForTheSameInputs() throws {
        #expect(try plan(["WordKit"], [word(), tally()]).steps.map(\.key) == plan(["WordKit"], [word(), tally()]).steps.map(\.key))
    }

    @Test func aNewTagChangesTheKey() throws {
        let a = try plan(["TallyKit"], [tally(tag: "1.0.0")]).steps[0].key
        let b = try plan(["TallyKit"], [tally(tag: "1.1.0")]).steps[0].key
        #expect(a != b)
    }

    @Test func aFlagChangeChangesTheKey() throws {
        let a = try plan(["TallyKit"], [tally()]).steps[0].key
        let b = try plan(["TallyKit"], [tally(flag: #", swiftSettings: [.define("X")]"#)]).steps[0].key
        #expect(a != b)
    }

    @Test func aToolchainChangeChangesTheKey() throws {
        let packages = try [tally()]
        let a = try PackageBuildPlan.make(imports: ["TallyKit"], packages: packages, env: env, cacheRoot: cacheRoot).steps[0].key
        let newer = BuildEnvironment(
            triple: env.triple, sdk: env.sdk, resourceDir: env.resourceDir, moduleCachePath: env.moduleCachePath,
            pluginServerPath: env.pluginServerPath, pluginPath: env.pluginPath, linkPlatform: env.linkPlatform,
            minOS: env.minOS, sdkVersion: env.sdkVersion, clangRuntime: env.clangRuntime, compilerID: "swiftlang-newer")
        let b = try PackageBuildPlan.make(imports: ["TallyKit"], packages: packages, env: newer, cacheRoot: cacheRoot).steps[0].key
        #expect(a != b)
    }

    @Test func anotherSDKVersionChangesTheKey() throws {
        let packages = try [tally()]
        let a = try PackageBuildPlan.make(imports: ["TallyKit"], packages: packages, env: env, cacheRoot: cacheRoot).steps[0].key
        let other = BuildEnvironment(
            triple: env.triple, sdk: env.sdk, resourceDir: env.resourceDir, moduleCachePath: env.moduleCachePath,
            pluginServerPath: env.pluginServerPath, pluginPath: env.pluginPath, linkPlatform: env.linkPlatform,
            minOS: env.minOS, sdkVersion: env.sdkVersion + ".1", clangRuntime: env.clangRuntime, compilerID: env.compilerID)
        let b = try PackageBuildPlan.make(imports: ["TallyKit"], packages: packages, env: other, cacheRoot: cacheRoot).steps[0].key
        #expect(a != b)
    }

    @Test func aDependencyChangeInvalidatesItsDependentsButNotItsDependencies() throws {
        let before = try plan(["WordKit"], [word(), tally(tag: "1.0.0")]).steps
        let after = try plan(["WordKit"], [word(), tally(tag: "1.1.0")]).steps
        func key(_ steps: [PackageBuildStep], _ module: String) -> String { steps.first { $0.module == module }!.key }
        #expect(key(before, "WordCore") == key(after, "WordCore"))
        #expect(key(before, "TallyKit") != key(after, "TallyKit"))
        #expect(key(before, "WordKit") != key(after, "WordKit"))
    }

    // MARK: header-only C shims

    private func numerics() throws -> PackageBuildInput {
        try input("swift-numerics", manifest: """
        let package = Package(name: "swift-numerics", products: [.library(name: "RealModule", targets: ["RealModule"])],
          targets: [.target(name: "_NumericsShims"), .target(name: "RealModule", dependencies: ["_NumericsShims"])])
        """, files: ["Sources/_NumericsShims/shims.c": "#include \"shims.h\"\n", "Sources/_NumericsShims/include/shims.h": "static inline int f(void) { return 1; }\n",
                     "Sources/RealModule/R.swift": swiftFile], products: ["RealModule"])
    }

    private func algorithms() throws -> PackageBuildInput {
        try input("swift-algorithms", manifest: """
        let package = Package(name: "swift-algorithms", products: [.library(name: "Algorithms", targets: ["Algorithms"])],
          dependencies: [.package(url: "https://github.com/o/swift-numerics", from: "1.0.0")],
          targets: [.target(name: "Algorithms", dependencies: [.product(name: "RealModule", package: "swift-numerics")])])
        """, files: ["Sources/Algorithms/A.swift": swiftFile], products: ["Algorithms"], dependencies: ["swift-numerics"])
    }

    @Test func aShimIsAStepWithoutSourcesOrObject() throws {
        let p = try plan(["RealModule"], [numerics()])
        #expect(p.steps.map(\.module) == ["_NumericsShims", "RealModule"])
        #expect(p.steps[0].kind == .headerOnlyC)
        #expect(p.steps[0].sources.isEmpty)
        #expect(p.objectPaths == [p.steps[1].objectFile.path], "a shim contributes no object")
        #expect(p.appImportPaths == [p.steps[1].directory.path], "a shim has no swiftmodule to import")
    }

    @Test func shimFlagsReachEveryDependentCompileTransitivelyAndTheApp() throws {
        let p = try plan(["Algorithms"], [algorithms(), numerics()])
        #expect(p.steps.map(\.module) == ["_NumericsShims", "RealModule", "Algorithms"])
        let dir = p.steps[0].directory.path
        let flags = ["-Xcc", "-fmodule-map-file=\(dir)/module.modulemap", "-Xcc", "-I\(dir)"]
        func contains(_ args: [String]) -> Bool { args.indices.contains { $0 + 3 < args.count && Array(args[$0...($0 + 3)]) == flags } }
        #expect(try contains(p.steps[1].arguments(env: env)), "the target that imports the shim")
        #expect(try contains(p.steps[2].arguments(env: env)), "a package that only imports RealModule")
        #expect(contains(p.appClangFlags), "the app's own compile")
        #expect(throws: BuildArgsError.noSources, "a shim has nothing to compile") { try p.steps[0].arguments(env: env) }
    }

    @Test func modulesWithoutShimsGetNoClangFlags() throws {
        let p = try plan(["WordKit"], [word(), tally()])
        #expect(p.appClangFlags.isEmpty)
        #expect(try !p.steps[2].arguments(env: env).contains("-Xcc"))
    }

    // MARK: errors

    @Test func packagesThatNeedEachOtherAreACycle() throws {
        let a = try input("a", manifest: """
        let package = Package(name: "A", products: [.library(name: "A", targets: ["A"])],
          dependencies: [.package(url: "https://github.com/o/b", from: "1.0.0")],
          targets: [.target(name: "A", dependencies: [.product(name: "B", package: "b")])])
        """, files: ["Sources/A/a.swift": swiftFile], products: ["A"], dependencies: ["b"])
        let b = try input("b", manifest: """
        let package = Package(name: "B", products: [.library(name: "B", targets: ["B"])],
          dependencies: [.package(url: "https://github.com/o/a", from: "1.0.0")],
          targets: [.target(name: "B", dependencies: [.product(name: "A", package: "a")])])
        """, files: ["Sources/B/b.swift": swiftFile], products: ["B"], dependencies: ["a"])
        #expect(throws: PackageBuildPlanError.self) { try plan(["A"], [a, b]) }
    }

    @Test func aNeededPackageThatIsNotPinnedIsAnError() throws {
        #expect(throws: PackageBuildPlanError.self) { try plan(["WordKit"], [word()]) }
    }

    @Test func aTargetTheValidatorRejectsSurfacesItsReason() throws {
        let bad = try input("bad", manifest: """
        let package = Package(name: "Bad", products: [.library(name: "Bad", targets: ["Bad"])], targets: [.target(name: "Bad")])
        """, files: ["Sources/Bad/b.swift": swiftFile, "Sources/Bad/x.m": "x"], products: ["Bad"])
        do { _ = try plan(["Bad"], [bad]); Issue.record("planned") }
        catch let error as PackageBuildPlanError { #expect(error.message.contains("Objective-C")) }
    }

    @Test func twoPackagesVendingTheSameModuleNameConflict() throws {
        let one = try tally()
        let two = try input("othertally", manifest: """
        let package = Package(name: "Other", products: [.library(name: "TallyKit", targets: ["TallyKit"])], targets: [.target(name: "TallyKit")])
        """, files: ["Sources/TallyKit/T.swift": swiftFile], products: ["TallyKit"])
        #expect(throws: PackageBuildPlanError.self) { try plan(["TallyKit"], [one, two]) }
    }
}


private func greet(_ extra: [String: String] = [:], name: String = "GreetKit", flag: String = #", resources: [.process("Resources")]"#,
                   accessor: @escaping @Sendable (String) -> String = ResourceAccessor.source) throws -> PackageBuildPlan {
    let package = try input("greetkit", manifest: """
    let package = Package(name: "\(name)", defaultLocalization: "en", products: [.library(name: "GreetKit", targets: ["GreetKit"])],
      targets: [.target(name: "GreetKit"\(flag))])
    """, files: ["Sources/GreetKit/G.swift": swiftFile, "Sources/GreetKit/Resources/greeting.txt": "hello"].merging(extra) { _, new in new },
        products: ["GreetKit"])
    return try PackageBuildPlan.make(imports: ["GreetKit"], packages: [package], env: env, cacheRoot: cacheRoot, accessorSource: accessor)
}

@Suite struct PackageResourcePlanTests {
    @Test func targetWithResourcesGetsAccessorSource() throws {
        let step = try #require(try greet().steps.first)
        let bundle = try #require(step.resourceBundle)
        #expect(bundle.directoryName == "GreetKit_GreetKit.bundle")
        #expect(bundle.files.map(\.destination) == ["greeting.txt"])
        #expect(bundle.defaultLocalization == "en")
        let accessor = try #require(step.sources.last)
        #expect(accessor == step.directory.appendingPathComponent("resource_bundle_accessor.swift"))
        #expect(step.sources.count == 2, "the target's own file plus the accessor")
        #expect(bundle.accessorSource == ResourceAccessor.source(bundleName: "GreetKit_GreetKit.bundle"))
    }

    @Test func planListsItsResourceBundles() throws {
        let p = try greet()
        #expect(p.resourceBundles.map(\.directoryName) == ["GreetKit_GreetKit.bundle"])
    }

    @Test func accessorNamesBundle() {
        let text = ResourceAccessor.source(bundleName: "Kit_Kit.bundle")
        #expect(text.contains(#"appendingPathComponent("Kit_Kit.bundle")"#))
        #expect(text.contains("extension Foundation.Bundle"))
        #expect(text.contains("static let module"))
        #expect(text.contains("fatalError"))
        #expect(text.contains("Kit_Kit.bundle"), "the failure message names the bundle")
    }

    @Test func accessorEscapesTheNameItEmbeds() {
        let text = ResourceAccessor.source(bundleName: "A\"\\(x)_B.bundle")
        #expect(!text.contains(#"("A"\(x)_B.bundle")"#), "a quote or interpolation can't end the literal")
        #expect(text.contains(#"A\"\\(x)_B.bundle"#))
    }

    @Test func aPackageNameThatIsNotAFolderNameIsRejected() {
        #expect(throws: PackageBuildPlanError.self) { try greet(name: "../Evil") }
    }

    @Test func noResourcesNoAccessor() throws {
        let step = try #require(try greet(flag: "").steps.first)
        #expect(step.resourceBundle == nil)
        #expect(step.sources.count == 1)
        #expect(try greet(flag: "").resourceBundles.isEmpty)
    }

    @Test func keyChangesWhenResourceChanges() throws {
        #expect(try greet().steps[0].key == greet().steps[0].key)
        #expect(try greet().steps[0].key != greet(["Sources/GreetKit/Resources/greeting.txt": "changed"]).steps[0].key)
        #expect(try greet().steps[0].key != greet(["Sources/GreetKit/Resources/more.txt": "x"]).steps[0].key)
        #expect(try greet().steps[0].key != greet(flag: #", resources: [.copy("Resources")]"#).steps[0].key, ".copy and .process differ")
    }

    @Test func keyChangesWhenAccessorChanges() throws {
        let a = try greet().steps[0].key
        let b = try greet(accessor: { ResourceAccessor.source(bundleName: $0) + "// v2\n" }).steps[0].key
        #expect(a != b)
    }
}
