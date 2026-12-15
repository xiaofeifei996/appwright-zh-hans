import Foundation
import Testing
@testable import EditRunKit

@Suite struct SDKChoicesTests {
    private static func pin(_ version: String) -> SDKCatalog.Pin {
        SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: version, indexSHA256: String(repeating: "a", count: 64), resourceName: "iphoneos-\(version)")
    }
    private let catalog = SDKCatalog.Catalog(pins: [pin("27.3"), pin("27.2")])

    @Test func listsEveryCatalogVersionNewestFirstWithItsInstallState() {
        let choices = SDKChoices.options(projectVersion: "27.2", installed: ["27.2"], catalog: catalog)
        #expect(choices.map(\.version) == ["27.3", "27.2"])
        #expect(choices.map(\.isInstalled) == [false, true])
    }

    @Test func keepsAProjectVersionTheCatalogLacksSoThePickerHasASelection() {
        let choices = SDKChoices.options(projectVersion: "28.0", installed: ["27.2"], catalog: catalog)
        #expect(choices.map(\.version) == ["28.0", "27.3", "27.2"])
        #expect(choices.first?.isCataloged == false)
        #expect(choices.first?.isInstalled == false)
    }

    @Test func usedByNamesTheProjectsAndCountsThem() {
        #expect(SDKChoices.usedByText([]) == nil)
        #expect(SDKChoices.usedByText(["Todo"]) == "Used by 1 project: Todo")
        #expect(SDKChoices.usedByText(["A", "B", "C"]) == "Used by 3 projects: A, B, C")
    }
}
