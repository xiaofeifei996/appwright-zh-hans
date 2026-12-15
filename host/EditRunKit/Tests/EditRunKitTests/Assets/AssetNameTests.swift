import Testing
import Foundation
@testable import EditRunKit

@Suite struct AssetNameTests {
    private func validate(_ name: String, existing: [String] = [], swift: [String] = []) -> Result<AssetName.Validated, ToolInputError> {
        AssetName.validate(name, existingAssets: existing, swiftFiles: swift)
    }

    @Test(arguments: ["photo.jpg", "_a.b-c.JSON", String(repeating: "a", count: 60) + ".png", "beep.WAV", "Model.mlmodel"])
    func acceptsPlainNamesWithAllowedExtensions(name: String) throws {
        let ok = try validate(name).get()
        #expect(ok.name == name)
        #expect(!ok.isOverwrite)
    }

    @Test func aSixtyFourCharacterNameIsTheLongestAccepted() throws {
        let name = String(repeating: "a", count: 60) + ".png"
        #expect(name.count == 64)
        _ = try validate(name).get()
        #expect(throws: ToolInputError.self) { try validate("a" + name).get() }
    }

    @Test(arguments: ["../x.png", "a/b.png", ".hidden.png", "-x.png", "x.swift", "x.exe", "x", "x.png\u{0007}", "", "a b.png", "é.png"])
    func rejectsUnsafeOrUnknownNames(name: String) {
        #expect(throws: ToolInputError.self) { try validate(name).get() }
    }

    @Test func aCaseDifferentDuplicateOfAnExistingAssetIsAnOverwriteKeepingTheExistingSpelling() throws {
        let ok = try validate("Photo.PNG", existing: ["photo.png"]).get()
        #expect(ok.isOverwrite)
        #expect(ok.name == "photo.png")
    }

    @Test func overwritingTheExactSameNameIsReported() throws {
        let ok = try validate("data.json", existing: ["data.json"]).get()
        #expect(ok.isOverwrite)
    }

    @Test func aNameClashingWithASwiftFileIsRejected() {
        #expect(throws: ToolInputError.self) { try validate("a.txt", swift: ["A.txt"]).get() }
    }

    @Test func kindFollowsTheLowercasedExtension() {
        #expect(AssetKind(fileName: "x.JPG") == .image)
        #expect(AssetKind(fileName: "x.csv") == .text)
        #expect(AssetKind(fileName: "x.csv")?.isText == true)
        #expect(AssetKind(fileName: "x.png")?.isText == false)
        #expect(AssetKind(fileName: "x.m4a") == .audio)
        #expect(AssetKind(fileName: "x.mov") == .video)
        #expect(AssetKind(fileName: "x.otf") == .font)
        #expect(AssetKind(fileName: "x.pdf") == .pdf)
        #expect(AssetKind(fileName: "x.mlmodel") == .model)
        #expect(AssetKind(fileName: "x.exe") == nil)
    }
}
