import Foundation
import Testing
@testable import EditRunKit

@Suite struct AgentAppNameTests {
    @Test(arguments: [("Fingerpaint", "Fingerpaint"), ("  Moon Phase \n", "Moon Phase"),
                      ("\"Habit Streak\"", "Habit Streak"), ("“Fingerpaint”", "Fingerpaint"), ("'Dice'", "Dice"),
                      ("Dice 🎲 Roller", "Dice Roller"), ("🔥Streak🔥", "Streak"), ("Moon   Phase", "Moon Phase")])
    func cleansTrimsQuotesEmojiAndSpacing(raw: String, expected: String) {
        #expect(AgentAppName.clean(raw) == expected)
    }

    @Test(arguments: ["", "   ", "\"\"", "🎲🔥", " ' ' "])
    func rejectsAnEmptyResult(raw: String) {
        #expect(AgentAppName.clean(raw) == nil)
    }

    @Test func capsOnAWordBoundary() throws {
        let name = try #require(AgentAppName.clean("Weather Forecast Dashboard"))
        #expect(name == "Weather")
        #expect(name.count <= AgentAppName.maxLength)
        #expect(AgentAppName.clean("Moon Phases Tracker") == "Moon Phases")
    }

    @Test func aSingleLongWordIsCutAtTheLimit() throws {
        let name = try #require(AgentAppName.clean("Internationalization"))
        #expect(name.count == AgentAppName.maxLength)
    }

    @Test func keepsDigitsAndDigitOnlyNamesAreNotTreatedAsEmoji() {
        #expect(AgentAppName.clean("2048") == "2048")
        #expect(AgentAppName.clean("Day 1") == "Day 1")
    }
}
