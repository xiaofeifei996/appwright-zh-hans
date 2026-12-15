import Foundation
import Testing
@testable import EditRunKit

@Suite struct SDKCatalogTests {
    private func pin(_ version: String, name: String = "iphoneos") -> SDKCatalog.Pin {
        SDKCatalog.Pin(sdkName: name, sdkVersion: version, indexSHA256: String(repeating: "a", count: 64), resourceName: "\(name)-\(version)")
    }

    @Test func lookupFindsThePinOfThatVersion() {
        let catalog = SDKCatalog.Catalog(pins: [pin("27.3"), pin("27.2")])
        #expect(catalog.pin(sdkName: "iphoneos", version: "27.2") == pin("27.2"))
    }

    @Test func anUnknownVersionOrNameIsNil() {
        let catalog = SDKCatalog.Catalog(pins: [pin("27.2")])
        #expect(catalog.pin(sdkName: "iphoneos", version: "26.0") == nil)
        #expect(catalog.pin(sdkName: "iphonesimulator", version: "27.2") == nil)
    }

    @Test func newestIsTheHighestVersionNumericallyRegardlessOfListOrder() {
        let catalog = SDKCatalog.Catalog(pins: [pin("27.9"), pin("27.10"), pin("26.4")])
        #expect(catalog.newest(sdkName: "iphoneos")?.sdkVersion == "27.10")
    }

    @Test func newestOfAnUnknownNameIsNil() {
        #expect(SDKCatalog.Catalog(pins: [pin("27.2")]).newest(sdkName: "watchos") == nil)
    }

    @Test func versionsAreListedNewestFirst() {
        let catalog = SDKCatalog.Catalog(pins: [pin("26.4"), pin("27.10"), pin("27.9")])
        #expect(catalog.pins(sdkName: "iphoneos").map(\.sdkVersion) == ["27.10", "27.9", "26.4"])
    }

    @Test func theBundledCatalogIsListedNewestFirstAndWellFormed() {
        let list = SDKCatalog.iphoneos
        #expect(!list.isEmpty)
        #expect(list.map(\.sdkVersion) == SDKCatalog.Catalog.bundled.pins(sdkName: "iphoneos").map(\.sdkVersion))
        for pin in list {
            #expect(pin.sdkName == "iphoneos")
            #expect(pin.resourceName == "iphoneos-\(pin.sdkVersion)")
            #expect(pin.indexSHA256.count == 64 && pin.indexSHA256.allSatisfy(\.isHexDigit))
        }
        #expect(SDKCatalog.Catalog.bundled.newest(sdkName: "iphoneos") == list.first)
        #expect(SDKCatalog.remoteIndexURL == nil)
    }
}
