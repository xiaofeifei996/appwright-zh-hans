import Testing
import Foundation
@testable import EditRunKit

@Suite struct AssetPathTests {
    private func validate(_ path: String, files: [String] = [], folders: [String] = [], swift: [String] = [],
                          executable: String? = "MyApp") -> Result<AssetName.Validated, ToolInputError> {
        AssetPath.validate(path, existingFiles: files, existingFolders: folders, swiftFiles: swift, executableName: executable)
    }

    private func validateFolder(_ path: String, files: [String] = [], folders: [String] = [], swift: [String] = [],
                                executable: String? = "MyApp") -> Result<AssetPath.ValidatedFolder, ToolInputError> {
        AssetPath.validateFolder(path, existingFiles: files, existingFolders: folders, swiftFiles: swift, executableName: executable)
    }

    @Test(arguments: ["a.png", "Sounds/click.caf", "a/b/c.json", "a/b/c/d.txt", "fr.lproj/Localizable.strings", "zh-Hans.lproj/x.stringsdict"])
    func acceptsNestedPathUpToFourLevels(path: String) throws {
        let ok = try validate(path).get()
        #expect(ok.name == path)
        #expect(!ok.isOverwrite)
    }

    @Test func rejectsFiveLevels() {
        #expect(throws: ToolInputError.self) { try validate("a/b/c/d/e.png").get() }
        #expect(throws: ToolInputError.self) { try validateFolder("a/b/c/d/e").get() }
    }

    @Test(arguments: ["..", "../x.png", "a/../x.png", ".", "./x.png", "a/./x.png", "a//b.png", "/a.png", "a/", "", "/",
                      ".hidden/x.png", "a/.hidden.png", "a\\b.png", "a/b c.png", "a/é.png", "a/b\u{0000}.png", "a/-x.png"])
    func rejectsTraversal(path: String) {
        #expect(throws: ToolInputError.self) { try validate(path).get() }
    }

    @Test func foldersCannotUseTraversalEither() {
        for path in ["..", "a/..", ".", "a//b", "/a", "a/", "", ".hidden", "a/.hidden"] {
            #expect(throws: ToolInputError.self) { try validateFolder(path).get() }
        }
    }

    @Test func folderNeedsNoExtension() throws {
        #expect(try validateFolder("Sounds").get().path == "Sounds")
        #expect(try validateFolder("fr.lproj").get().path == "fr.lproj")
        #expect(try validateFolder("a/b/c").get().path == "a/b/c")
        // A file still needs one, even inside a folder.
        #expect(throws: ToolInputError.self) { try validate("Sounds/click").get() }
        #expect(throws: ToolInputError.self) { try validate("Sounds/click.exe").get() }
        // Only the last component needs it.
        #expect(try validate("no_ext_folder/click.caf").get().name == "no_ext_folder/click.caf")
    }

    @Test func eachComponentIsCappedAtSixtyFourCharacters() throws {
        let long = String(repeating: "a", count: 64)
        #expect(throws: ToolInputError.self) { try validateFolder("\(long)a").get() }
        _ = try validateFolder(long).get()
        #expect(throws: ToolInputError.self) { try validate("\(long)a/x.png").get() }
    }

    @Test func caseInsensitiveCollisionReusesSpelling() throws {
        let overwrite = try validate("sounds/CLICK.CAF", files: ["Sounds/click.caf"]).get()
        #expect(overwrite.isOverwrite)
        #expect(overwrite.name == "Sounds/click.caf")
        // A new file inside an existing folder takes the folder's spelling.
        let sibling = try validate("sounds/beep.caf", files: ["Sounds/click.caf"]).get()
        #expect(sibling.name == "Sounds/beep.caf")
        #expect(!sibling.isOverwrite)
        let viaFolder = try validate("DECKS/a.json", folders: ["Decks"]).get()
        #expect(viaFolder.name == "Decks/a.json")
        let folder = try validateFolder("DECKS", folders: ["Decks"]).get()
        #expect(folder == AssetPath.ValidatedFolder(path: "Decks", isExisting: true))
    }

    @Test func fileCannotShadowFolder() {
        #expect(throws: ToolInputError.self) { try validate("Sounds.png", folders: ["sounds.png"]).get() }
        #expect(throws: ToolInputError.self) { try validate("a/b.json", files: ["a/b.json/c.png"]).get() }
    }

    @Test func folderCannotShadowFile() {
        #expect(throws: ToolInputError.self) { try validateFolder("a.png", files: ["A.png"]).get() }
        // No prefix of the path may be an existing file.
        #expect(throws: ToolInputError.self) { try validate("a.json/b.png", files: ["a.json"]).get() }
        #expect(throws: ToolInputError.self) { try validateFolder("a.json/b", files: ["A.JSON"]).get() }
    }

    @Test func reservedTopLevelNames() {
        for path in ["MyApp/x.png", "myapp/x.png", "Info.plist", "info.plist/x.png", "_CodeSignature/x.png", "_codesignature/x.png",
                     "Frameworks/x.png", "frameworks/x.json", "Foo.bundle/x.png", "FOO.BUNDLE/x.png", "Foo.Bundle/a/b.png"] {
            #expect(throws: ToolInputError.self, "\(path)") { try validate(path).get() }
        }
        for folder in ["MyApp", "Frameworks", "Foo.bundle", "_CodeSignature", "Info.plist"] {
            #expect(throws: ToolInputError.self, "\(folder)") { try validateFolder(folder).get() }
        }
        // A reserved name reports as reserved, not as a bad extension.
        if case .failure(let error) = validate("Info.plist") { #expect(error.message.contains("reserved")) } else { Issue.record("accepted") }
    }

    @Test func reservedOnlyAtTopLevel() throws {
        _ = try validate("Sounds/Frameworks/x.png").get()
        _ = try validate("Sounds/MyApp/x.png").get()
        _ = try validate("Sounds/Foo.bundle/x.png").get()
        _ = try validateFolder("Sounds/_CodeSignature").get()
        // With no executable name nothing extra is reserved.
        _ = try validate("MyApp/x.png", executable: nil).get()
    }

    @Test func localizationExtensionsAllowed() throws {
        #expect(try validate("fr.lproj/Localizable.strings").get().kind == .text)
        #expect(try validate("fr.lproj/Localizable.stringsdict").get().kind == .text)
        #expect(try validate("Localizable.xcstrings").get().kind == .text)
        #expect(AssetKind(fileName: "x.xcstrings") == .text)
    }

    @Test func swiftClashAppliesOnlyToSingleComponentPaths() throws {
        #expect(throws: ToolInputError.self) { try validate("a.txt", swift: ["A.txt"]).get() }
        _ = try validate("sub/a.txt", swift: ["A.txt"]).get()
    }

    @Test func errorsNameThePath() {
        if case .failure(let error) = validate("a/../x.png") { #expect(error.message.contains("a/../x.png")) } else { Issue.record("accepted") }
    }
}
