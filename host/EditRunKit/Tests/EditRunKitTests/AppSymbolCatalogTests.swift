import Testing
import Foundation
#if canImport(AppKit)
import AppKit
#endif
@testable import EditRunKit

@Suite struct AppSymbolCatalogTests {
    @Test func curatedSetIsSizedAndUnique() {
        let names = AppSymbolCatalog.curated
        #expect(names.count >= 140 && names.count <= 170)
        #expect(Set(names).count == names.count)
        #expect(names.contains(AppIcon.defaultSymbol))
    }

    @Test func emptyQueryReturnsEverything() {
        #expect(AppSymbolCatalog.search("") == AppSymbolCatalog.curated)
        #expect(AppSymbolCatalog.search("   ") == AppSymbolCatalog.curated)
    }

    @Test func searchIsCaseInsensitiveSubstring() {
        let hits = AppSymbolCatalog.search("HEART")
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.lowercased().contains("heart") })
    }

    @Test func dotsAreTreatedAsSpaces() {
        #expect(AppSymbolCatalog.search("app fill").contains("app.fill"))
        #expect(AppSymbolCatalog.search("app.fill").contains("app.fill"))
    }

    @Test func noMatchReturnsEmpty() {
        #expect(AppSymbolCatalog.search("zzzznotasymbol").isEmpty)
    }

    #if canImport(AppKit)
    /// macOS stand-in for the iOS `UIImage(systemName:)` check: every curated name must be a real SF Symbol.
    @Test func everyCuratedNameResolves() {
        let unknown = AppSymbolCatalog.curated.filter {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil
        }
        #expect(unknown.isEmpty, "unknown symbols: \(unknown)")
    }
    #endif
}
