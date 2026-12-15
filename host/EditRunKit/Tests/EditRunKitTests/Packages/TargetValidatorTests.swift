import Foundation
import Testing
@testable import EditRunKit

private func manifest(_ body: String) throws -> PackageManifest {
    try PackageManifest.parse("// swift-tools-version:5.9\nimport PackageDescription\n\(body)")
}

private func validate(_ body: String, files: [String: String], products: [String]) throws -> ValidatedClosure {
    let tree = try makePackageTree(files)
    return try TargetValidator.validate(manifest: manifest(body), root: tree, products: products)
}

private func rejection(_ body: String, files: [String: String], products: [String], sourceLocation: SourceLocation = #_sourceLocation) -> TargetRejection? {
    do { _ = try validate(body, files: files, products: products); Issue.record("accepted", sourceLocation: sourceLocation); return nil }
    catch let error as TargetRejection { return error }
    catch { Issue.record("unexpected \(error)", sourceLocation: sourceLocation); return nil }
}

private let swiftFile = "public let x = 1\n"

@Suite struct TargetValidatorTests {
    @Test func acceptsAPureSwiftLibraryAndListsItsSources() throws {
        let closure = try validate(
            #"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K")])"#,
            files: ["Sources/K/B.swift": swiftFile, "Sources/K/A.swift": swiftFile, "Sources/K/sub/C.swift": swiftFile,
                    "Sources/K/K.docc/Intro.md": "doc"],
            products: ["K"])
        #expect(closure.targets.map(\.target.name) == ["K"])
        #expect(closure.targets[0].kind == .swift)
        #expect(closure.targets[0].sourceFiles.map(\.lastPathComponent) == ["A.swift", "B.swift", "C.swift"])
    }

    @Test func onlyTheClosureOfTheRequestedProductIsValidated() throws {
        // `Used` is fine; `Unused` has C code, an executable and a macro exist too: none of them is reachable.
        let closure = try validate("""
        let package = Package(name: "K", products: [.library(name: "Used", targets: ["Used"]), .library(name: "Unused", targets: ["Unused"])],
          targets: [.target(name: "Used", dependencies: ["Shared"]), .target(name: "Shared"), .target(name: "Unused", publicHeadersPath: "include"),
                    .executableTarget(name: "tool"), .macro(name: "M"), .testTarget(name: "KTests")])
        """, files: ["Sources/Used/U.swift": swiftFile, "Sources/Shared/S.swift": swiftFile, "Sources/Unused/u.c": "int x;"], products: ["Used"])
        #expect(closure.targets.map(\.target.name) == ["Shared", "Used"], "dependencies first")
    }

    @Test func aDependencyChainIsOrderedDependenciesFirst() throws {
        let closure = try validate("""
        let package = Package(name: "K", products: [.library(name: "A", targets: ["A"])],
          targets: [.target(name: "A", dependencies: ["B", .target(name: "C")]), .target(name: "B", dependencies: ["C"]), .target(name: "C")])
        """, files: ["Sources/A/a.swift": swiftFile, "Sources/B/b.swift": swiftFile, "Sources/C/c.swift": swiftFile], products: ["A"])
        #expect(closure.targets.map(\.target.name) == ["C", "B", "A"])
    }

    @Test func aCycleIsRejected() {
        let r = rejection("""
        let package = Package(name: "K", products: [.library(name: "A", targets: ["A"])],
          targets: [.target(name: "A", dependencies: ["B"]), .target(name: "B", dependencies: ["A"])])
        """, files: ["Sources/A/a.swift": swiftFile, "Sources/B/b.swift": swiftFile], products: ["A"])
        #expect(r?.reason.contains("cycle") == true)
    }

    @Test func externalProductsAreReportedForTheResolver() throws {
        let closure = try validate("""
        let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])],
          dependencies: [.package(url: "https://github.com/apple/swift-numerics.git", from: "1.0.0")],
          targets: [.target(name: "K", dependencies: [.product(name: "RealModule", package: "swift-numerics"), "Other"])])
        """, files: ["Sources/K/k.swift": swiftFile], products: ["K"])
        #expect(closure.external == [.init(product: "RealModule", package: "swift-numerics"), .init(product: "Other", package: nil)])
    }

    @Test func aByNameDependencyOnALocalTargetIsLocal() throws {
        let closure = try validate("""
        let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K", dependencies: ["Local"]), .target(name: "Local")])
        """, files: ["Sources/K/k.swift": swiftFile, "Sources/Local/l.swift": swiftFile], products: ["K"])
        #expect(closure.external.isEmpty)
        #expect(closure.targets.count == 2)
    }

    @Test func rejectsEachUnbuildableTargetKindWithItsName() {
        let cases: [(String, String)] = [
            (#".executableTarget(name: "T")"#, "executable"), (#".macro(name: "T")"#, "macro"),
            (#".plugin(name: "T", capability: .buildTool())"#, "plugin"), (#".binaryTarget(name: "T", path: "T.xcframework")"#, "binary"),
            (#".systemLibrary(name: "T")"#, "system"),
        ]
        for (target, word) in cases {
            let r = rejection("let package = Package(name: \"K\", products: [.library(name: \"T\", targets: [\"T\"])], targets: [\(target)])",
                              files: ["Sources/T/t.swift": swiftFile], products: ["T"])
            #expect(r?.target == "T")
            #expect(r?.reason.lowercased().contains(word) == true, "\(word): \(r?.reason ?? "")")
        }
    }

    @Test func rejectsAssetCatalogsStoryboardsAndShadersEvenWithoutARule() {
        for file in ["Assets.xcassets/Contents.json", "Main.storyboard", "V.xib", "M.xcdatamodeld/x", "Shaders.metal"] {
            let implicit = rejection(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K")])"#,
                                     files: ["Sources/K/k.swift": swiftFile, "Sources/K/\(file)": "x"], products: ["K"])
            #expect(implicit?.reason.contains("resources") == true, "\(file)")
        }
    }

    @Test func anExcludedResourceFileIsFine() throws {
        _ = try validate(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K", exclude: ["Preview.xcassets"])])"#,
                         files: ["Sources/K/k.swift": swiftFile, "Sources/K/Preview.xcassets/Contents.json": "{}"], products: ["K"])
    }

    @Test func rejectsRealCAndObjectiveCAndCxx() {
        for file in ["x.c", "x.m", "x.mm", "x.cpp", "x.cc", "x.h"] {
            let r = rejection(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K")])"#,
                              files: ["Sources/K/k.swift": swiftFile, "Sources/K/\(file)": "int f(void) { return 1; }"], products: ["K"])
            #expect(r?.reason.contains("C, C++ or Objective-C") == true, "\(file)")
        }
        let include = rejection(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K")])"#,
                                files: ["Sources/K/k.swift": swiftFile, "Sources/K/include/k.h": "x"], products: ["K"])
        #expect(include?.reason.contains("C, C++ or Objective-C") == true)
    }

    @Test func aHeaderOnlyCShimIsAccepted() throws {
        let closure = try validate("""
        let package = Package(name: "N", products: [.library(name: "Real", targets: ["Real"])],
          targets: [.target(name: "Real", dependencies: ["_Shims"]), .target(name: "_Shims")])
        """, files: [
            "Sources/Real/r.swift": swiftFile,
            "Sources/_Shims/_Shims.c": "// only here to build the module\n/* block */\n#include \"_Shims.h\"\n",
            "Sources/_Shims/include/_Shims.h": "static inline int f(void) { return 1; }",
            "Sources/_Shims/include/module.modulemap": "module _Shims { header \"_Shims.h\" }",
        ], products: ["Real"])
        #expect(closure.targets.map(\.target.name) == ["_Shims", "Real"])
        let shim = closure.targets[0]
        #expect(shim.kind == .headerOnlyC)
        #expect(shim.headers == ["_Shims.h"])
        #expect(shim.includeDirectory?.lastPathComponent == "include")
    }

    @Test(arguments: ["../..", "..", ".", "a/b", "a\\b", "x\u{0}y", "x\ny"])
    func aTargetNameThatCouldLeaveTheSourceFolderIsRejected(name: String) throws {
        let literal = name.unicodeScalars.map { $0.value < 0x20 || $0 == "\\" || $0 == "\"" ? String(format: "\\u{%x}", $0.value) : String($0) }.joined()
        let manifestText = "let package = Package(name: \"K\", products: [.library(name: \"K\", targets: [\"\(literal)\"])], targets: [.target(name: \"\(literal)\")])"
        // A decoy that a traversing name would otherwise reach: `Sources/../..` is the package's parent.
        let tree = try makePackageTree(["Sources/K/k.swift": swiftFile])
        let outside = tree.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try "public let leaked = 1\n".write(to: outside.appendingPathComponent("leak.swift"), atomically: true, encoding: .utf8)
        do {
            let m = try manifest(manifestText)
            _ = try TargetValidator.validate(manifest: m, root: tree, products: ["K"])
            Issue.record("accepted \(name.debugDescription)")
        } catch is TargetRejection {
        } catch is PackageManifestError {
            // refusing at parse time is also a rejection
        }
    }

    @Test(arguments: [
        "include/a\" header \"/private/x.h",
        "include/a\nheader \"/private/x.h",
        "include/a\\b.h",
        "include/a b.h",
        "include/umbrella.h\" umbrella \"/etc",
    ])
    func aShimWithAHeaderNameThatCouldInjectIntoTheModuleMapIsRejected(header: String) throws {
        let tree = try makePackageTree(["Sources/S/s.c": "#include \"s.h\"\n"])
        let directory = tree.appendingPathComponent("Sources/S")
        let url = directory.appendingPathComponent(header)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: url, atomically: true, encoding: .utf8)
        let m = try manifest(#"let package = Package(name: "N", products: [.library(name: "S", targets: ["S"])], targets: [.target(name: "S")])"#)
        do {
            _ = try TargetValidator.validate(manifest: m, root: tree, products: ["S"])
            Issue.record("accepted \(header.debugDescription)")
        } catch is TargetRejection {}
    }

    @Test func headerPathsWithDotDotOrEmptyComponentsAreUnsafe() {
        for path in ["../x.h", "a/../x.h", "a//x.h", "/x.h", "./x.h", "", "a/"] { #expect(!TargetValidator.isSafeHeaderPath(path), "\(path)") }
        for path in ["x.h", "a/b.h", "a-b_c+d.v2.h"] { #expect(TargetValidator.isSafeHeaderPath(path), "\(path)") }
    }

    @Test func aShimWithNestedAndPunctuatedHeaderNamesIsStillAccepted() throws {
        let closure = try validate(#"let package = Package(name: "N", products: [.library(name: "S", targets: ["S"])], targets: [.target(name: "S")])"#,
                                   files: ["Sources/S/s.c": "#include \"s.h\"\n", "Sources/S/include/s.h": "x", "Sources/S/include/sub/a-b_c+d.v2.h": "y"],
                                   products: ["S"])
        #expect(closure.targets[0].headers == ["s.h", "sub/a-b_c+d.v2.h"])
    }

    @Test func aCShimWithRealCodeOrSettingsOrSwiftIsRejected() {
        let manifest = #"let package = Package(name: "N", products: [.library(name: "S", targets: ["S"])], targets: [.target(name: "S")])"#
        let withCode = rejection(manifest, files: ["Sources/S/s.c": "#include \"s.h\"\nint g(void) { return 2; }", "Sources/S/include/s.h": "int g(void);"], products: ["S"])
        #expect(withCode?.reason.contains("C, C++ or Objective-C") == true)
        let withSettings = rejection(#"let package = Package(name: "N", products: [.library(name: "S", targets: ["S"])], targets: [.target(name: "S", cSettings: [.define("X")])])"#,
                                     files: ["Sources/S/s.c": "#include \"s.h\"", "Sources/S/include/s.h": "x"], products: ["S"])
        #expect(withSettings?.reason.contains("C, C++ or Objective-C") == true)
        let mixed = rejection(manifest, files: ["Sources/S/s.c": "#include \"s.h\"", "Sources/S/include/s.h": "x", "Sources/S/s.swift": swiftFile], products: ["S"])
        #expect(mixed?.reason.contains("C, C++ or Objective-C") == true)
        let extraHeader = rejection(manifest, files: ["Sources/S/s.c": "#include \"s.h\"", "Sources/S/include/s.h": "x", "Sources/S/other.h": "y"], products: ["S"])
        #expect(extraHeader?.reason.contains("C, C++ or Objective-C") == true)
    }

    @Test func rejectsUnsafeFlagsAndInteropAndBuildToolPlugins() {
        let unsafe = rejection(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K", swiftSettings: [.unsafeFlags(["-O"])])])"#,
                               files: ["Sources/K/k.swift": swiftFile], products: ["K"])
        #expect(unsafe?.reason.contains("unsafeFlags") == true)
        let plugin = rejection(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K", plugins: [.plugin(name: "Gen")])])"#,
                               files: ["Sources/K/k.swift": swiftFile], products: ["K"])
        #expect(plugin?.reason.contains("plugin") == true)
    }

    @Test func aTargetWithNoSwiftFilesIsRejected() {
        let r = rejection(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K")])"#,
                          files: ["Sources/K/README.md": "x"], products: ["K"])
        #expect(r?.reason.contains("no Swift") == true)
    }

    @Test func customPathSourcesAndExcludeAreHonoured() throws {
        let closure = try validate(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K", path: "Lib/Core", exclude: ["Skip.swift", "gen"], sources: ["A.swift", "inner"])])"#,
                                   files: ["Lib/Core/A.swift": swiftFile, "Lib/Core/Skip.swift": swiftFile, "Lib/Core/B.swift": swiftFile,
                                           "Lib/Core/inner/C.swift": swiftFile, "Lib/Core/gen/D.swift": swiftFile], products: ["K"])
        #expect(closure.targets[0].sourceFiles.map(\.lastPathComponent) == ["A.swift", "C.swift"])
    }

    @Test func theConventionalSourceFolderNamesAreSearched() throws {
        for folder in ["Sources", "Source", "src", "srcs"] {
            let closure = try validate(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K")])"#,
                                       files: ["\(folder)/K/k.swift": swiftFile], products: ["K"])
            #expect(closure.targets[0].sourceFiles.count == 1, "\(folder)")
        }
    }

    @Test func asDeclaredPathCannotEscapeThePackage() {
        let r = rejection(#"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K", path: "../outside")])"#,
                          files: ["Sources/K/k.swift": swiftFile], products: ["K"])
        #expect(r?.reason.contains("path") == true)
    }

    @Test func aRequestedProductThatIsNotALibraryOrIsMissingFails() {
        let m = #"let package = Package(name: "K", products: [.library(name: "K", targets: ["K"]), .executable(name: "tool", targets: ["K"])], targets: [.target(name: "K")])"#
        #expect(rejection(m, files: ["Sources/K/k.swift": swiftFile], products: ["Nope"])?.reason.contains("no library product") == true)
        #expect(rejection(m, files: ["Sources/K/k.swift": swiftFile], products: ["tool"])?.reason.contains("no library product") == true)
    }

    @Test func rejectionMessagesNameTheTarget() {
        let r = TargetRejection(target: "CKit", reason: "it has C code")
        #expect(r.message == "CKit can't be built: it has C code.")
    }
}


private func resourceClosure(_ rules: String, files: [String: String], limits: PackageLimits = .standard,
                             prepare: (URL) throws -> Void = { _ in }) throws -> ValidatedClosure {
    let tree = try makePackageTree(files.merging(["Sources/K/k.swift": swiftFile]) { first, _ in first })
    try prepare(tree)
    let manifest = try PackageManifest.parse("""
    // swift-tools-version:5.9
    import PackageDescription
    let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])], targets: [.target(name: "K", resources: [\(rules)])])
    """)
    return try TargetValidator.validate(manifest: manifest, root: tree, products: ["K"], limits: limits)
}

private func resourceRejection(_ rules: String, files: [String: String], limits: PackageLimits = .standard,
                               prepare: (URL) throws -> Void = { _ in }, sourceLocation: SourceLocation = #_sourceLocation) -> TargetRejection? {
    do { _ = try resourceClosure(rules, files: files, limits: limits, prepare: prepare); Issue.record("accepted", sourceLocation: sourceLocation); return nil }
    catch let error as TargetRejection { return error }
    catch { Issue.record("unexpected \(error)", sourceLocation: sourceLocation); return nil }
}

private func destinations(_ closure: ValidatedClosure) -> [String] { closure.targets[0].resources.map(\.destination).sorted() }

@Suite struct TargetResourceTests {
    @Test func processResourcesAccepted() throws {
        let closure = try resourceClosure(#".process("Resources")"#, files: [
            "Sources/K/Resources/greeting.txt": "hi", "Sources/K/Resources/sub/data.json": "{}",
            "Sources/K/Resources/fr.lproj/Localizable.strings": "\"a\" = \"b\";",
        ])
        #expect(destinations(closure) == ["data.json", "fr.lproj/Localizable.strings", "greeting.txt"], ".process flattens, but keeps the lproj folder")
        let resources = closure.targets[0].resources
        #expect(resources.allSatisfy { !$0.isCopy })
        #expect(resources.allSatisfy { FileManager.default.fileExists(atPath: $0.source.path) })
    }

    @Test func copyKeepsDirectory() throws {
        let closure = try resourceClosure(#".copy("Data"), .copy("one.json")"#, files: [
            "Sources/K/Data/a.json": "{}", "Sources/K/Data/sub/b.json": "{}", "Sources/K/one.json": "{}",
        ])
        #expect(destinations(closure) == ["Data/a.json", "Data/sub/b.json", "one.json"])
        #expect(closure.targets[0].resources.allSatisfy { $0.isCopy })
    }

    @Test func aNestedCopyPathKeepsItsLastComponent() throws {
        let closure = try resourceClosure(#".copy("Static/Decks")"#, files: ["Sources/K/Static/Decks/a.json": "{}"])
        #expect(destinations(closure) == ["Decks/a.json"])
    }

    @Test func lprojAccepted() throws {
        // Anything goes inside a language folder, as it does for SwiftPM; a stray type outside one doesn't.
        let closure = try resourceClosure(#".process("Resources")"#, files: [
            "Sources/K/Resources/en.lproj/Page.html": "<p>", "Sources/K/Resources/fr.lproj/Nested/Deep.html": "<p>",
        ])
        #expect(destinations(closure) == ["en.lproj/Page.html", "fr.lproj/Deep.html"])
    }

    @Test func xcassetsStillRejectedWithTodaysMessage() {
        for file in ["Assets.xcassets/Contents.json", "Main.storyboard", "V.xib", "M.xcdatamodeld/x", "Shaders.metal"] {
            let r = resourceRejection(#".process("Resources")"#, files: ["Sources/K/Resources/\(file)": "x"])
            #expect(r?.reason == "it has resources (asset catalogs, storyboards, shaders), and resources aren't supported", "\(file): \(r?.reason ?? "")")
        }
    }

    @Test func unknownTypeUnderRuleRejected() {
        let r = resourceRejection(#".copy("Data")"#, files: ["Sources/K/Data/ok.json": "{}", "Sources/K/Data/tool.sh": "#!/bin/sh"])
        #expect(r?.reason.contains("tool.sh") == true)
        #expect(r?.reason.contains("type") == true)
        #expect(resourceRejection(#".process("R")"#, files: ["Sources/K/R/extra.swift": swiftFile]) != nil, "Swift files aren't resources")
    }

    @Test func uncoveredNonSwiftIgnored() throws {
        let closure = try resourceClosure("", files: ["Sources/K/notes.md": "x", "Sources/K/blob.bin": "x", "Sources/K/Docs/readme.txt": "x"])
        #expect(closure.targets[0].resources.isEmpty)
        let partly = try resourceClosure(#".process("Used")"#, files: ["Sources/K/Used/a.txt": "x", "Sources/K/Unused/b.bin": "x"])
        #expect(destinations(partly) == ["a.txt"])
    }

    @Test(arguments: ["../Other", "/etc", "R/../../Other", "R/../../../etc", "..", ".", "", "R/./x", "~/x", "R\\x"])
    func rulePathOutsideTargetRejected(path: String) {
        let r = resourceRejection(".process(\"\(path)\")", files: ["Sources/K/R/a.txt": "x", "Sources/Other/b.txt": "x"])
        #expect(r != nil, "\(path)")
        #expect(r?.reason.contains("resource") == true, "\(path): \(r?.reason ?? "")")
    }

    @Test func aRuleWhoseFolderIsASymlinkToOutsideIsRejected() {
        let r = resourceRejection(#".process("Link")"#, files: ["Sources/K/Real/a.txt": "x", "Outside/secret.txt": "s"], prepare: { tree in
            try FileManager.default.createSymbolicLink(at: tree.appendingPathComponent("Sources/K/Link"),
                                                       withDestinationURL: tree.appendingPathComponent("Outside"))
        })
        #expect(r?.reason.contains("symbolic link") == true)
    }

    @Test func aSymlinkedParentOfTheRulePathIsRejected() {
        let r = resourceRejection(#".process("Via/Res")"#, files: ["Outside/Res/secret.txt": "s"], prepare: { tree in
            try FileManager.default.createSymbolicLink(at: tree.appendingPathComponent("Sources/K/Via"),
                                                       withDestinationURL: tree.appendingPathComponent("Outside"))
        })
        #expect(r?.reason.contains("symbolic link") == true)
    }

    @Test func symlinksAndHiddenFilesInsideARuleAreSkipped() throws {
        let closure = try resourceClosure(#".process("R")"#, files: [
            "Sources/K/R/a.txt": "x", "Sources/K/R/.hidden.txt": "x", "Sources/K/R/.git/config": "x", "Outside/secret.txt": "s",
        ], prepare: { tree in
            let r = tree.appendingPathComponent("Sources/K/R")
            try FileManager.default.createSymbolicLink(at: r.appendingPathComponent("leak.txt"), withDestinationURL: tree.appendingPathComponent("Outside/secret.txt"))
            try FileManager.default.createSymbolicLink(at: r.appendingPathComponent("dir"), withDestinationURL: tree.appendingPathComponent("Outside"))
        })
        #expect(destinations(closure) == ["a.txt"])
    }

    @Test func missingRulePathRejected() {
        let r = resourceRejection(#".process("Nope")"#, files: [:])
        #expect(r?.reason.contains("Nope") == true)
    }

    @Test func flattenClashRejected() {
        let r = resourceRejection(#".process("R")"#, files: ["Sources/K/R/a/x.txt": "1", "Sources/K/R/b/x.txt": "2"])
        #expect(r?.reason.contains("a/x.txt") == true && r?.reason.contains("b/x.txt") == true, "names both: \(r?.reason ?? "")")
    }

    @Test func clashesIgnoreCaseAndSpanRules() {
        #expect(resourceRejection(#".process("R")"#, files: ["Sources/K/R/a/Logo.png": "1", "Sources/K/R/b/logo.PNG": "2"]) != nil)
        #expect(resourceRejection(#".process("A"), .process("B")"#, files: ["Sources/K/A/x.txt": "1", "Sources/K/B/x.txt": "2"]) != nil)
    }

    @Test func unsafeFileNamesRejected() {
        let r = resourceRejection(#".process("R")"#, files: ["Sources/K/R/bad\nname.txt": "x"])
        #expect(r?.reason.contains("name") == true)
    }

    @Test func excludeStillAppliesToRules() throws {
        let manifest = try PackageManifest.parse("""
        // swift-tools-version:5.9
        import PackageDescription
        let package = Package(name: "K", products: [.library(name: "K", targets: ["K"])],
          targets: [.target(name: "K", exclude: ["R/skip.bin"], resources: [.process("R")])])
        """)
        let root = try makePackageTree(["Sources/K/k.swift": swiftFile, "Sources/K/R/a.txt": "x", "Sources/K/R/skip.bin": "x"])
        let closure = try TargetValidator.validate(manifest: manifest, root: root, products: ["K"])
        #expect(destinations(closure) == ["a.txt"])
    }

    @Test func tooManyOrTooLargeResourcesRejected() {
        let files = ["Sources/K/R/a.txt": "x", "Sources/K/R/b.txt": "x", "Sources/K/R/c.txt": "x"]
        #expect(resourceRejection(#".process("R")"#, files: files, limits: PackageLimits(resourceFiles: 2)) != nil)
        #expect(resourceRejection(#".process("R")"#, files: ["Sources/K/R/big.txt": String(repeating: "x", count: 100)],
                                  limits: PackageLimits(resourceBytes: 50)) != nil)
    }
}
