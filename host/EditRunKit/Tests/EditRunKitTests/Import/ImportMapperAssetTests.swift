import Testing
import Foundation
@testable import EditRunKit

@Suite struct ImportMapperAssetTests {
    private let app = Data("@main struct A {}".utf8)

    private func map(_ files: [String: Data], limits: ImportMapper.Limits = .standard) throws -> ImportMapping {
        var all = files
        all["Sources/App/App.swift"] = app
        return try TreeFixture.map(.memory(all), name: "R", limits: limits)
    }

    @Test func nestedResourcesKeepTheirPath() throws {
        let mapping = try map([
            "Sources/App/Resources/Sounds/click.caf": Data("caff....".utf8),
            "Sources/App/Resources/fr.lproj/Localizable.strings": Data("\"a\" = \"b\";".utf8),
            "Assets/data.json": Data("{}".utf8),
        ])
        #expect(Set(mapping.plan.assets.map(\.name)) == ["Sounds/click.caf", "fr.lproj/Localizable.strings", "data.json"])
        #expect(mapping.report.renames.isEmpty)
        #expect(!mapping.report.warnings.contains { if case .assetsOutsideResources = $0 { true } else { false } })
    }

    @Test func aFileTooDeepIsFlattenedAndReported() throws {
        let mapping = try map(["Resources/a/b/c/d/deep.json": Data("{}".utf8), "Resources/deep.json": Data("[]".utf8)])
        #expect(mapping.plan.assets == [
            .init(name: "deep.json", path: "Resources/deep.json"),
            .init(name: "deep_2.json", path: "Resources/a/b/c/d/deep.json"),
        ])
        #expect(mapping.report.renames == [.init(from: "Resources/a/b/c/d/deep.json", to: "deep_2.json")])
    }

    @Test func filesOutsideResourcesGoToTheTopAndAreCounted() throws {
        let mapping = try map(["docs/shot.png": TreeFixture.pngData, "docs/guide.md": Data("# R".utf8)])
        #expect(Set(mapping.plan.assets.map(\.name)) == ["shot.png", "guide.md"])
        #expect(mapping.report.warnings.contains(.assetsOutsideResources(2)))
        #expect(mapping.report.renames.isEmpty)
    }

    @Test func anOversizeFileIsSkipped() throws {
        let mapping = try map(["Resources/big.json": Data(count: 11), "Resources/ok.json": Data(count: 10)],
                              limits: .init(fileBytes: 10, projectBytes: 100))
        #expect(mapping.plan.assets.map(\.name) == ["ok.json"])
        #expect(mapping.report.skips == [.init(path: "Resources/big.json", reason: .tooLarge(limit: 10))])
    }

    @Test func theQuotaSkipsWhatWouldPassItInPathOrder() throws {
        let mapping = try map([
            "Resources/a.json": Data(count: 4), "Resources/b.json": Data(count: 4),
            "Resources/c.json": Data(count: 4), "Resources/d.json": Data(count: 1),
        ], limits: .init(fileBytes: 10, projectBytes: 10))
        #expect(mapping.plan.assets.map(\.name) == ["a.json", "b.json", "d.json"])
        #expect(mapping.report.skips == [.init(path: "Resources/c.json", reason: .overQuota(limit: 10))])
    }

    @Test func aMagicByteMismatchIsSkipped() throws {
        let mapping = try map(["Resources/fake.png": Data("not a png".utf8), "Resources/real.png": TreeFixture.pngData])
        #expect(mapping.plan.assets.map(\.name) == ["real.png"])
        #expect(mapping.report.skips == [.init(path: "Resources/fake.png", reason: .wrongContents(expected: "a PNG"))])
    }

    @Test func shareSourceAssetsObeyTheLimitsToo() throws {
        let json = #"{"formatVersion":2,"name":"S"}"#
        let mapping = try TreeFixture.map(.memory([
            "S/project.json": Data(json.utf8), "S/A.swift": app, "S/Assets/big.json": Data(count: 11),
        ]), limits: .init(fileBytes: 10, projectBytes: 100))
        #expect(mapping.plan.assets.isEmpty)
        #expect(mapping.report.skips == [.init(path: "S/Assets/big.json", reason: .tooLarge(limit: 10))])
    }

    @Test func resourceFilesClaimTheQuotaBeforeLooseFiles() throws {
        let mapping = try map(["docs/a.json": Data(count: 8), "Sources/App/Resources/b.json": Data(count: 8)],
                              limits: .init(fileBytes: 10, projectBytes: 10))
        #expect(mapping.plan.assets.map(\.name) == ["b.json"])
        #expect(mapping.report.skips == [.init(path: "docs/a.json", reason: .overQuota(limit: 10))])
    }

    @Test func topLevelRepoDocsAreCountedNotImported() throws {
        let mapping = try map(["README.md": Data("# R".utf8), "LICENSE.md": Data("MIT".utf8), "CHANGELOG.md": Data("1".utf8),
                               "contributing.md": Data("c".utf8), "docs/README.md": Data("# D".utf8)])
        #expect(mapping.plan.assets.map(\.name) == ["README.md"])
        #expect(mapping.plan.assets.first?.path == "docs/README.md")
        #expect(mapping.report.skippedByKind[.repoDocs] == 4)
    }

    @Test func repoDocsInsideAZipWrapperAreTopLevelToo() throws {
        let mapping = try TreeFixture.map(.memory(["Repo/README.md": Data("# R".utf8), "Repo/App.swift": app]))
        #expect(mapping.plan.assets.isEmpty)
        #expect(mapping.report.skippedByKind[.repoDocs] == 1)
    }
}
