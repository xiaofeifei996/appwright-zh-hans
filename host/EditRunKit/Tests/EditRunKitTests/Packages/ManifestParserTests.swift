import Foundation
import Testing
@testable import EditRunKit

private func fixture(_ name: String) throws -> String {
    let parts = name.split(separator: "/").map(String.init)
    let dir = "Fixtures/Packages/manifests" + (parts.count > 1 ? "/" + parts[0] : "")
    let file = parts.last!
    let url = try #require(Bundle.module.url(forResource: file, withExtension: "swift", subdirectory: dir))
    return try String(contentsOf: url, encoding: .utf8)
}

private func parse(_ name: String) throws -> PackageManifest { try PackageManifest.parse(fixture(name)) }

private func v(_ text: String) -> SemanticVersion { SemanticVersion(tag: text)! }

private func parseInline(_ body: String, tools: String = "5.9") throws -> PackageManifest {
    try PackageManifest.parse("// swift-tools-version:\(tools)\nimport PackageDescription\n\(body)")
}

private func expectUnreadable(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) {
    do { _ = try PackageManifest.parse(source); Issue.record("parsed", sourceLocation: sourceLocation) }
    catch let error as PackageManifestError {
        guard case .unreadable = error else { Issue.record("wrong error \(error)", sourceLocation: sourceLocation); return }
        #expect(error.message.hasPrefix("Can't read this package's Package.swift"), sourceLocation: sourceLocation)
    } catch { Issue.record("unexpected \(error)", sourceLocation: sourceLocation) }
}

@Suite struct ManifestParserTests {
    // MARK: Real manifests

    @Test func swiftAlgorithms() throws {
        let m = try parse("swift-algorithms")
        #expect(m.name == "swift-algorithms")
        #expect(m.toolsVersion == v("5.7.0"))
        #expect(m.products.map(\.name) == ["Algorithms"])
        #expect(m.dependencies.map(\.url) == ["https://github.com/apple/swift-numerics.git"])
        #expect(m.dependencies[0].requirement == .versions(.upToNextMajor(from: v("1.0.0"))))
        let algorithms = try #require(m.target(named: "Algorithms"))
        #expect(algorithms.kind == .regular)
        #expect(algorithms.dependencies == [.product(name: "RealModule", package: "swift-numerics")])
        #expect(m.target(named: "SwiftAlgorithmsTests")?.kind == .test)
        #expect(m.languageMode(for: algorithms) == 5)
    }

    @Test func swiftNumericsUsesATopLevelStringArray() throws {
        let m = try parse("swift-numerics")
        #expect(m.products.map(\.name) == ["ComplexModule", "Numerics", "RealModule"])
        let real = try #require(m.target(named: "RealModule"))
        #expect(real.exclude == ["CMakeLists.txt", "README.md"])
        #expect(real.dependencies == [.byName("_NumericsShims")])
        #expect(m.target(named: "_NumericsShims")?.kind == .regular)
        #expect(m.target(named: "ComplexTests")?.kind == .test)
    }

    @Test func argumentParserDropsTheTrailingMacOSBlock() throws {
        let m = try parse("swift-argument-parser")
        #expect(m.products.map(\.kind) == [.library, .plugin, .plugin])
        #expect(m.target(named: "count-lines") == nil)
        #expect(m.target(named: "roll")?.kind == .executable)
        #expect(m.target(named: "roll")?.path == "Examples/roll")
        #expect(m.target(named: "GenerateManual")?.kind == .plugin)
        #expect(m.target(named: "ArgumentParserExampleTests")?.hasResources == true)
        #expect(m.target(named: "ArgumentParser")?.exclude == ["CMakeLists.txt"])
    }

    @Test func swiftCollectionsIsUnreadable() throws {
        expectUnreadable(try fixture("swift-collections"))
    }

    @Test func introspectAppliesItsForLoopSettingsToEveryTarget() throws {
        let m = try parse("swiftui-introspect")
        #expect(m.toolsVersion == v("6.2.0"))
        let target = try #require(m.target(named: "SwiftUIIntrospect"))
        #expect(target.path == "Sources")
        let flags = target.settings.flags
        for feature in ["ExistentialAny", "ImmutableWeakCaptures", "InferIsolatedConformances", "InternalImportsByDefault",
                        "MemberImportVisibility", "NonisolatedNonsendingByDefault"] {
            #expect(flags.contains(["-enable-upcoming-feature", feature]), "missing \(feature)")
        }
        #expect(m.languageMode(for: target) == 6)
    }

    // MARK: Rejected shapes are recorded, not failed

    @Test func cTargetsAreRecorded() throws {
        let m = try parse("rejects/c-target")
        let c = try #require(m.target(named: "CKit"))
        #expect(c.publicHeadersPath == "include")
        #expect(c.hasCSettings)
        #expect(m.target(named: "SwiftSide")?.publicHeadersPath == nil)
    }

    @Test func resourcesAreRecorded() throws {
        let target = try #require(try parse("rejects/resources").target(named: "Assets"))
        #expect(target.hasResources)
        #expect(target.resources == [.process("Resources"), .copy("data.json")])
    }

    @Test func readsProcessAndCopyRules() throws {
        let m = try parseInline("""
        let package = Package(name: "Kit", targets: [
          .target(name: "Kit", resources: [.process("Resources"), .copy("data"), .process("Single.txt")]),
          .target(name: "Plain"),
        ])
        """)
        let kit = try #require(m.target(named: "Kit"))
        #expect(kit.resources == [.process("Resources"), .copy("data"), .process("Single.txt")])
        #expect(kit.hasResources)
        #expect(kit.settings.unsupported.isEmpty)
        #expect(m.target(named: "Plain")?.resources == [])
        #expect(m.target(named: "Plain")?.hasResources == false)
    }

    @Test(arguments: [#".embedInCode("secret.txt")"#, #".process("Strings", localization: .base)"#, #".unknownRule("x")"#])
    func unknownResourceRuleUnsupported(rule: String) throws {
        let m = try parseInline("""
        let package = Package(name: "Kit", targets: [.target(name: "Kit", resources: [\(rule)])])
        """)
        let reason = try #require(m.target(named: "Kit")?.settings.unsupported.first)
        #expect(reason.contains("resource"), "\(reason)")
    }

    @Test(arguments: [
        #"defaultLocalization: "fr","#, #"defaultLocalization: .init("fr"),"#, #"defaultLocalization: LanguageTag("fr"),"#,
    ])
    func readsDefaultLocalization(argument: String) throws {
        let m = try parseInline("""
        let package = Package(name: "Kit", \(argument) targets: [.target(name: "Kit")])
        """)
        #expect(m.defaultLocalization == "fr")
        #expect(try parseInline(#"let package = Package(name: "Kit", targets: [])"#).defaultLocalization == nil)
    }

    @Test func binaryMacroPluginSystemAndExecutableKinds() throws {
        let m = try parse("rejects/binary-macro-plugin")
        #expect(m.target(named: "Frame")?.kind == .binary)
        #expect(m.target(named: "LibMacros")?.kind == .macro)
        #expect(m.target(named: "CSqlite")?.kind == .systemLibrary)
        #expect(m.target(named: "Gen")?.kind == .plugin)
        #expect(m.target(named: "tool")?.kind == .executable)
        let flagged = try #require(m.target(named: "Flagged"))
        #expect(flagged.settings.unsupported.contains { $0.contains("unsafeFlags") })
        #expect(flagged.settings.unsupported.contains { $0.contains("C++ interoperability") })
    }

    @Test func branchRevisionAndPathDependenciesAreMarkedUnsupported() throws {
        let m = try parse("rejects/branch-dependency")
        let reasons = m.dependencies.map { dep -> String? in if case .unsupported(let why) = dep.requirement { why } else { nil } }
        #expect(reasons[0]?.contains("branch") == true)
        #expect(reasons[1]?.contains("revision") == true)
        #expect(reasons[2]?.contains("local") == true)
        #expect(reasons[3] == nil)
        #expect(m.dependencies[3].requirement == .versions(.upToNextMajor(from: v("1.0.0"))))
    }

    // MARK: Unreadable and too new

    @Test func unrecognisedConstructsFailWithTheStandardMessage() throws {
        expectUnreadable(try fixture("rejects/hash-if"))
        expectUnreadable(try fixture("rejects/computed"))
    }

    @Test func aToolsVersionAboveTheCompilerNeedsANewerSwift() throws {
        do { _ = try parse("rejects/too-new"); Issue.record("parsed") }
        catch let error as PackageManifestError {
            #expect(error == .needsNewerSwift(tools: "6.5"))
            #expect(error.message.contains("newer Swift"))
        }
    }

    @Test func aMissingToolsVersionLineIsUnreadable() {
        expectUnreadable("import PackageDescription\nlet package = Package(name: \"X\")")
    }

    @Test func otherHashIfBlocksFail() {
        let base = "// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: \"X\", targets: [.target(name: \"X\")])\n"
        expectUnreadable(base + "#if os(iOS)\npackage.targets.append(.target(name: \"Y\"))\n#endif\n")
        expectUnreadable(base + "#if os(macOS)\npackage.targets.append(.target(name: \"Y\"))\n#else\npackage.targets.append(.target(name: \"Z\"))\n#endif\n")
        expectUnreadable(base + "#if canImport(Foundation)\npackage.targets.append(.target(name: \"Y\"))\n#endif\n")
        expectUnreadable(base + "package.targets.append(.target(name: \"Y\"))\n")
    }

    @Test func trailingOSBlocksOfSeveralNonIOSPlatformsAreDropped() throws {
        let src = """
        // swift-tools-version:5.9
        import PackageDescription
        var package = Package(name: "X", products: [.library(name: "X", targets: ["X"])], targets: [.target(name: "X")])
        #if os(Linux) || os(Windows) || os(Android)
        package.targets.append(.target(name: "Linuxy"))
        #if os(Linux)
        package.targets.append(.target(name: "Nested"))
        #endif
        #endif
        """
        let m = try PackageManifest.parse(src)
        #expect(m.targets.map(\.name) == ["X"])
    }

    // MARK: Settings and language mode

    @Test func settingsAreFilteredForIOSDebug() throws {
        let m = try parse("rejects/settings-modes")
        let modes = try #require(m.target(named: "Modes"))
        let flags = modes.settings.flags
        #expect(flags.contains(["-DFEATURE"]) && flags.contains(["-DON_IOS_DEBUG"]))
        #expect(!flags.contains(["-DONLY_MAC"]) && !flags.contains(["-DONLY_RELEASE"]))
        #expect(flags.contains(["-enable-upcoming-feature", "ExistentialAny"]))
        #expect(flags.contains(["-enable-experimental-feature", "BuiltinModule"]))
        #expect(m.languageMode(for: modes) == 5)
    }

    @Test func packageLanguageModesPickTheHighestAndAConditionedDependencyDropsOut() throws {
        let m = try parse("rejects/settings-modes")
        let strict = try #require(m.target(named: "Strict"))
        #expect(m.languageMode(for: strict) == 6)
        #expect(strict.dependencies == [.target("Modes"), .product(name: "Algorithms", package: "swift-algorithms")])
    }

    @Test func languageModeFollowsTheToolsVersionWhenNothingElseSaysSo() throws {
        let body = "let package = Package(name: \"K\", products: [.library(name: \"K\", targets: [\"K\"])], targets: [.target(name: \"K\")])"
        let five = try parseInline(body, tools: "5.10")
        let six = try parseInline(body, tools: "6.1")
        #expect(five.languageMode(for: five.targets[0]) == 5)
        #expect(six.languageMode(for: six.targets[0]) == 6)
    }

    @Test func olderSwiftLanguageVersionsMapToFive() throws {
        let m = try parseInline("""
        let package = Package(name: "K", targets: [.target(name: "K", swiftSettings: [.swiftLanguageVersion(.v4_2)])],
                              swiftLanguageVersions: [.v4_2, .version("5")])
        """)
        #expect(m.languageMode(for: m.targets[0]) == 5)
    }

    // MARK: Lexing and requirement syntax

    @Test func commentsAndStringFormsAreLexed() throws {
        let m = try parseInline(#"""
        /* block /* nested */ still comment */
        // line comment with "quote and ( paren
        let raw = #"raw \(not interpolated) "quoted""#
        let multi = """
            has "quotes" and
            two lines
            """
        let package = Package(
            name: "Lexy",   // trailing comment
            products: [.library(name: "Lexy", targets: ["Lexy",]),],
            dependencies: [
                .package(url: "https://github.com/a/b.git", exact: "1.2.3"),
                .package(url: "https://github.com/a/c.git", "1.0.0"..<"2.0.0"),
                .package(url: "https://github.com/a/d.git", "1.0.0"..."1.5.0"),
                .package(url: "https://github.com/a/e.git", .upToNextMinor(from: "0.4.1")),
                .package(url: "https://github.com/a/f.git", .upToNextMajor(from: "2.0.0-beta.1")),
                .package(name: "Old", url: "https://github.com/a/g.git", from: "1.0.0"),
            ],
            targets: [.target(name: "Lexy", path: "Source/Lexy", sources: ["a.swift", "sub"], exclude: ["x.swift"])]
        )
        """#)
        #expect(m.name == "Lexy")
        let reqs = m.dependencies.map(\.requirement)
        #expect(reqs[0] == .versions(.exact(v("1.2.3"))))
        #expect(reqs[1] == .versions(.range(v("1.0.0"), upTo: v("2.0.0"), inclusive: false)))
        #expect(reqs[2] == .versions(.range(v("1.0.0"), upTo: v("1.5.0"), inclusive: true)))
        #expect(reqs[3] == .versions(.upToNextMinor(from: v("0.4.1"))))
        #expect(reqs[4] == .versions(.upToNextMajor(from: v("2.0.0"))))
        #expect(reqs[5] == .versions(.upToNextMajor(from: v("1.0.0"))))
        let target = m.targets[0]
        #expect(target.path == "Source/Lexy" && target.sources == ["a.swift", "sub"] && target.exclude == ["x.swift"])
    }

    @Test func interpolationInAnUnreadFieldIsFineButInANameIsNot() throws {
        _ = try parseInline("""
        let v = "x"
        let package = Package(name: "K", targets: [.plugin(name: "P", capability: .command(intent: .custom(verb: "go", description: "run \\(v)")))])
        """)
        expectUnreadable("// swift-tools-version:5.9\nlet v = \"x\"\nlet package = Package(name: \"K-\\(v)\")")
    }

    @Test func closuresAndComputedValuesAreUnreadable() {
        expectUnreadable("// swift-tools-version:5.9\nlet package = Package(name: \"K\", targets: [\"a\"].map { .target(name: $0) })")
        expectUnreadable("// swift-tools-version:5.9\nlet package = Package(name: \"K\", targets: makeTargets())")
        expectUnreadable("// swift-tools-version:5.9\nlet package = Package(name: \"K\", targets: [.target(name: \"A\" + \"B\")])")
    }

    @Test func aPackageWithoutAPackageValueIsUnreadable() {
        expectUnreadable("// swift-tools-version:5.9\nimport PackageDescription\nlet x = 1")
    }

    // MARK: Helpers on the model

    @Test func moduleNamesFollowC99Rules() {
        #expect(PackageManifest.moduleName(for: "swift-numerics") == "swift_numerics")
        #expect(PackageManifest.moduleName(for: "2D Kit") == "_2D_Kit")
        #expect(PackageManifest.moduleName(for: "Plain") == "Plain")
    }

    @Test func manifestSelectionPicksTheHighestVersionedFileNotAboveTheCompiler() {
        #expect(ManifestSelector.select(from: ["Package.swift", "Package@swift-5.9.swift", "Package@swift-6.5.swift"]) == "Package@swift-5.9.swift")
        #expect(ManifestSelector.select(from: ["Package.swift", "Package@swift-5.9.swift", "Package@swift-6.0.swift", "Package@swift-4.2.swift"]) == "Package@swift-6.0.swift")
        #expect(ManifestSelector.select(from: ["Package.swift", "Package@swift-6.5.swift"]) == "Package.swift")
        #expect(ManifestSelector.select(from: ["Package@swift-5.swift", "README.md"]) == "Package@swift-5.swift")
        #expect(ManifestSelector.select(from: ["README.md"]) == nil)
    }

    // MARK: Hostile input

    @Test func deeplyNestedBracketsAndParenthesesAreUnreadableNotACrash() {
        let depth = 5_000
        let brackets = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        let parens = String(repeating: "(", count: depth) + "1" + String(repeating: ")", count: depth)
        let calls = String(repeating: ".c(", count: depth) + String(repeating: ")", count: depth)
        for body in [brackets, parens, calls] {
            expectUnreadable("// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: \(body))")
        }
    }

    @Test func reasonableNestingStillParses() throws {
        let nested = String(repeating: "[", count: 20) + String(repeating: "]", count: 20)
        _ = try parseInline("let x = \(nested)\nlet package = Package(name: \"K\", targets: [])")
    }

    @Test func anOversizedManifestIsRefusedBeforeItIsLexed() {
        let filler = String(repeating: "// padding\n", count: 100_000)
        #expect(filler.utf8.count > 1 << 20)
        expectUnreadable("// swift-tools-version:5.9\nimport PackageDescription\n\(filler)let package = Package(name: \"K\")")
    }
}
