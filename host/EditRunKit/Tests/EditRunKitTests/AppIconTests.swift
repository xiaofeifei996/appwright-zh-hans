import Testing
import Foundation
@testable import EditRunKit

@Suite struct AppIconTests {
    @Test func paletteHasTwelveTints() {
        #expect(AppTint.allCases.count == 12)
    }

    @Test func derivedIconIsDeterministicAndGeneric() {
        let a = AppIcon.derived(from: "Weather")
        let b = AppIcon.derived(from: "Weather")
        #expect(a == b)
        #expect(a.symbol == "app.fill")
    }

    /// Pins FNV-1a 64 over the UTF-8 name, mod 12. If this changes, every legacy project's tint changes.
    @Test func derivedTintMatchesPinnedVectors() {
        #expect(AppIcon.derived(from: "Weather").tint == AppTint.allCases[Int(AppIcon.fnv1a64("Weather") % 12)])
        // FNV-1a 64 of "" is the offset basis; of "a" is 0xaf63dc4c8601ec8c.
        #expect(AppIcon.fnv1a64("") == 0xcbf29ce484222325)
        #expect(AppIcon.fnv1a64("a") == 0xaf63dc4c8601ec8c)
        #expect(AppIcon.derived(from: "Weather").tint == .green)  // independently computed with python
    }

    @Test func tintOutsidePaletteFailsToDecode() {
        let json = Data(#"{"symbol":"star","tint":"chartreuse"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppIcon.self, from: json) }
    }

    @Test func roundTripsThroughJSON() throws {
        let icon = AppIcon(symbol: "star.fill", tint: .indigo)
        let back = try JSONDecoder().decode(AppIcon.self, from: JSONEncoder().encode(icon))
        #expect(back == icon)
    }
}
