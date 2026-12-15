import Testing
import Foundation
@testable import EditRunKit

private let sources = [
    GrepSource(name: "App.swift", text: "import SwiftUI\n@main struct DemoApp: App {}\n"),
    GrepSource(name: "ContentView.swift", text: "struct ContentView: View {\n    var body: some View { Text(\"Hello\") }\n}\n"),
]

private func query(_ pattern: String, file: String? = nil, regex: Bool = false, max: Int = 50) -> GrepQuery {
    GrepQuery(pattern: pattern, file: file, isRegex: regex, maxResults: max)
}

@Suite struct GrepFilesTests {
    @Test func substringMatchIsCaseInsensitiveAndFormatsFileLineText() throws {
        let result = try GrepFiles.search(query("contentview"), in: sources).get()
        #expect(result.hits == ["ContentView.swift:1: struct ContentView: View {"])
        #expect(result.render() == "ContentView.swift:1: struct ContentView: View {")
    }

    @Test func regexMatches() throws {
        let result = try GrepFiles.search(query(#"struct \w+: (App|View)"#, regex: true), in: sources).get()
        #expect(result.hits.map { $0.prefix(while: { $0 != ":" }) } == ["App.swift", "ContentView.swift"])
    }

    @Test func aMetacharacterIsLiteralWithoutRegex() throws {
        let result = try GrepFiles.search(query("Text(\""), in: sources).get()
        #expect(result.hits.count == 1)
    }

    @Test func theFileFilterLimitsTheSearchToOneFile() throws {
        let result = try GrepFiles.search(query("struct", file: "App.swift"), in: sources).get()
        #expect(result.hits == ["App.swift:2: @main struct DemoApp: App {}"])
    }

    @Test func anUnknownFileIsAClearError() {
        let result = GrepFiles.search(query("x", file: "Nope.swift"), in: sources)
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.message.contains("Nope.swift"))
    }

    @Test func hitsAreCappedWithAMoreNote() throws {
        let many = [GrepSource(name: "A.swift", text: (1...80).map { "let v\($0) = 1" }.joined(separator: "\n"))]
        let result = try GrepFiles.search(query("let"), in: many).get()
        #expect(result.hits.count == 50)
        #expect(result.overflow == 30)
        #expect(result.render().hasSuffix("30 more matches"))
        #expect(result.hits.first == "A.swift:1: let v1 = 1")
    }

    @Test func aCallerCapSmallerThanFiftyApplies() throws {
        let many = [GrepSource(name: "A.swift", text: "a\na\na\n")]
        let result = try GrepFiles.search(query("a", max: 2), in: many).get()
        #expect(result.hits.count == 2 && result.overflow == 1)
    }

    @Test func aLongLineIsTrimmedThenCutTo200Characters() throws {
        let line = "   " + String(repeating: "x", count: 500)
        let result = try GrepFiles.search(query("xxx"), in: [GrepSource(name: "A.swift", text: line)]).get()
        #expect(result.hits == ["A.swift:1: " + String(repeating: "x", count: 200)])
    }

    @Test func noMatchesSaysSo() throws {
        let result = try GrepFiles.search(query("zzz"), in: sources).get()
        #expect(result.render() == "No matches.")
    }

    @Test func aRegexOverTwoHundredCharactersOrInvalidIsRejected() {
        #expect(GrepFiles.validate(query(String(repeating: "a", count: 201), regex: true)) != nil)
        #expect(GrepFiles.validate(query("([", regex: true)) != nil)
        #expect(GrepFiles.validate(query("", regex: false)) != nil)
        #expect(GrepFiles.validate(query(String(repeating: "a", count: 201), regex: false)) == nil)
    }

    // MARK: Bounds

    /// A clock that jumps ten seconds on every reading, so any deadline passes at its first check.
    private final class JumpingClock: @unchecked Sendable {
        private let lock = NSLock()
        private var readings = 0
        func now() -> Date { lock.withLock { readings += 1; return Date(timeIntervalSince1970: Double(readings) * 10) } }
    }

    @Test func aPathologicalPatternOnALargeLineStopsAtTheDeadlineWithATooSlowError() {
        // Exponential backtracking: without the deadline this never returns.
        let line = String(repeating: "a", count: GrepFiles.maxMatchedLine - 1) + "!"
        let clock = JumpingClock()
        let result = GrepFiles.search(query(#"(\w+\s?)+$"#, regex: true), in: [GrepSource(name: "data.json", text: line)], now: clock.now)
        guard case .failure(let error) = result else { Issue.record("expected the too-slow error"); return }
        #expect(error.message == "That pattern is too slow; simplify it.")
    }

    @Test func theDeadlineIsAlsoCheckedBetweenLines() {
        let text = String(repeating: "needle\n", count: 50)
        let clock = JumpingClock()
        let result = GrepFiles.search(query("needle"), in: [GrepSource(name: "a.json", text: text)], now: clock.now)
        guard case .failure(let error) = result else { Issue.record("expected the too-slow error"); return }
        #expect(error.message == GrepFiles.tooSlowMessage)
    }

    @Test func cancellationStopsTheSearchBetweenLines() {
        let text = String(repeating: "needle\n", count: 100)
        var checks = 0
        let result = GrepFiles.search(query("needle"), in: [GrepSource(name: "a.json", text: text)], isCancelled: {
            checks += 1
            return checks > 3
        })
        guard case .failure(let error) = result else { Issue.record("expected a cancellation error"); return }
        #expect(error.message == GrepFiles.cancelledMessage)
        #expect(checks == 4, "the search must stop at the first cancelled check, not run on")
    }

    @Test func aLineIsCutToTheMatchLimitBeforeMatching() throws {
        let filler = String(repeating: "x", count: GrepFiles.maxMatchedLine)
        let beyond = try GrepFiles.search(query("needle"), in: [GrepSource(name: "a.json", text: filler + "needle")]).get()
        #expect(beyond.hits.isEmpty, "text past the limit is not searched")
        let within = try GrepFiles.search(query("needle"), in: [GrepSource(name: "a.json", text: "needle" + filler)]).get()
        #expect(within.hits.count == 1)
        let regex = try GrepFiles.search(query("needle$", regex: true), in: [GrepSource(name: "a.json", text: filler + "needle")]).get()
        #expect(regex.hits.isEmpty)
    }
}

