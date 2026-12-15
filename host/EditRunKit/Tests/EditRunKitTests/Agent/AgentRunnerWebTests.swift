import Testing
import Foundation
@testable import EditRunKit

private final class FakeReader: WebPageReading, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(url: String, slice: PageSlice)] = []
    private let respond: @Sendable (String, PageSlice) -> WebReadResult
    init(respond: @escaping @Sendable (String, PageSlice) -> WebReadResult = { url, _ in
        .page(text: "PAGE TEXT for \(url)", title: "A Page", host: "example.com", bytes: 19 + url.count)
    }) { self.respond = respond }
    var calls: [(url: String, slice: PageSlice)] { lock.withLock { recorded } }
    func read(url: String, slice: PageSlice) async throws -> WebReadResult {
        lock.withLock { recorded.append((url, slice)) }
        return respond(url, slice)
    }
}

private final class FakeSearch: WebSearching, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var queries: [String] { lock.withLock { recorded } }
    func search(_ query: String) async throws -> WebSearchResult {
        lock.withLock { recorded.append(query) }
        return .results([.init(title: "T1", url: "https://t1.example/", snippet: "s1"), .init(title: "T2", url: "https://t2.example/", snippet: "s2")])
    }
}

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func read(_ id: String, _ url: String = "https://example.com/a", extra: String = "") -> ContentBlock {
    call(id, "read_page", #"{"url":"\#(url)"\#(extra)}"#)
}
private func search(_ id: String, _ query: String = "tide api") -> ContentBlock { call(id, "web_search", #"{"query":"\#(query)"}"#) }
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], web: AgentWeb?) throws -> (AgentRunner, ScriptedBackend) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("WebRunTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true })
    return (AgentRunner(backend: backend, executor: executor, model: .opus, web: web), backend)
}

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

@MainActor @Suite struct AgentRunnerWebTests {
    @Test func aPageReachesTheToolResultIsCountedAndLogged() async throws {
        let reader = FakeReader()
        let (runner, backend) = try makeRunner([tools(read("r1", extra: #","section":2"#)), done], web: AgentWeb(reader: reader, search: nil))
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result == ("r1", "PAGE TEXT for https://example.com/a", false))
        #expect(reader.calls.map(\.slice) == [.section(2)])
        #expect(runner.pageReads == 1)
        #expect(runner.log.contains { $0.kind == .readPage(url: "https://example.com/a", title: "A Page", host: "example.com", slice: .section(2), bytes: 40) })
    }

    @Test func theEleventhReadGetsTheCapErrorAndTheReaderRanTenTimes() async throws {
        let reader = FakeReader()
        let steps = (1...11).map { tools(read("r\($0)", "https://example.com/\($0)")) } + [done]
        let (runner, backend) = try makeRunner(steps, web: AgentWeb(reader: reader, search: nil))
        await runner.run(prompt: "x")
        let eleventh = try #require(results(backend.requests[11].messages.last).first)
        #expect(eleventh.isError)
        #expect(eleventh.text == AgentRunner.pageReadCapReached(10))
        #expect(reader.calls.count == 10)
        #expect(runner.pageReads == 10)
    }

    @Test func repeatReadsAndFailedReadsCountTowardTheCap() async throws {
        let reader = FakeReader { _, _ in .error("Can't read that page: the server answered HTTP 404.") }
        let steps = (1...11).map { tools(read("r\($0)")) } + [done]
        let (runner, backend) = try makeRunner(steps, web: AgentWeb(reader: reader, search: nil))
        await runner.run(prompt: "x")
        #expect(reader.calls.count == 10)
        let first = try #require(results(backend.requests[1].messages.last).first)
        #expect(first.isError && first.text.contains("404"))
        #expect(runner.pageReads == 10)
        #expect(runner.log.contains { if case .readPage = $0.kind { true } else { false } } == false)
    }

    @Test func aSearchReachesTheToolResultAndIsLoggedWithItsResultCount() async throws {
        let engine = FakeSearch()
        let (runner, backend) = try makeRunner([tools(search("s1")), done], web: AgentWeb(reader: FakeReader(), search: engine))
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result.text == "Web results for “tide api”:\n1. T1\n   https://t1.example/\n   s1\n2. T2\n   https://t2.example/\n   s2")
        #expect(runner.webSearches == 1)
        #expect(runner.log.contains { $0.kind == .searchedWeb(query: "tide api", results: 2) })
    }

    @Test func theSixthSearchGetsTheCapError() async throws {
        let engine = FakeSearch()
        let steps = (1...6).map { tools(search("s\($0)", "q\($0)")) } + [done]
        let (runner, backend) = try makeRunner(steps, web: AgentWeb(reader: FakeReader(), search: engine))
        await runner.run(prompt: "x")
        let sixth = try #require(results(backend.requests[6].messages.last).first)
        #expect(sixth.isError)
        #expect(sixth.text == AgentRunner.searchCapReached(5))
        #expect(engine.queries.count == 5)
    }

    @Test func searchWithoutAKeyIsATextErrorWhileReadingStillWorks() async throws {
        let (runner, backend) = try makeRunner([tools(search("s1"), read("r1")), done], web: AgentWeb(reader: FakeReader(), search: nil))
        await runner.run(prompt: "x")
        let rows = results(backend.requests[1].messages.last)
        #expect(rows[0].isError && rows[0].text.contains("Settings"))
        #expect(!rows[1].isError)
    }

    @Test func withoutAnyWebBothToolsReturnTheUnavailableError() async throws {
        let (runner, backend) = try makeRunner([tools(read("r1"), search("s1")), done], web: nil)
        await runner.run(prompt: "x")
        let rows = results(backend.requests[1].messages.last)
        #expect(rows.map(\.text) == [AgentRunner.webUnavailable, AgentRunner.webUnavailable])
        #expect(rows.allSatisfy { $0.isError })
    }

    @Test func theCountersSurviveAResumeThroughProgress() async throws {
        let web = AgentWeb(reader: FakeReader(), search: FakeSearch())
        let (first, _) = try makeRunner([tools(read("r1"), search("s1")), done], web: web)
        await first.run(prompt: "x")
        #expect(first.progress.pageReads == 1 && first.progress.webSearches == 1)
        let decoded = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONEncoder().encode(first.progress))
        let (second, _) = try makeRunner([tools(read("r2")), done], web: web)
        await second.run(resuming: [AgentMessage(role: .user, content: [.text("go on")])], progress: decoded, prompt: "x")
        #expect(second.pageReads == 2 && second.webSearches == 1)
    }

    @Test func aResumeAtTheCapKeepsRefusing() async throws {
        let (runner, backend) = try makeRunner([tools(read("r1"), search("s1")), done], web: AgentWeb(reader: FakeReader(), search: FakeSearch()))
        var progress = AgentRunner.Progress()
        progress.pageReads = 10; progress.webSearches = 5
        await runner.run(resuming: [AgentMessage(role: .user, content: [.text("go on")])], progress: progress, prompt: "x")
        #expect(results(backend.requests[1].messages.last).map(\.text) == [AgentRunner.pageReadCapReached(10), AgentRunner.searchCapReached(5)])
    }

    @Test func aProgressSavedBeforeTheWebToolsDecodesWithZeroCounts() throws {
        let data = try JSONEncoder().encode(AgentRunner.Progress())
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "pageReads"); object.removeValue(forKey: "webSearches")
        let old = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.pageReads == 0 && old.webSearches == 0)
    }

    @Test func aWebLogEntryRoundTripsThroughCoding() throws {
        let kinds: [AgentLogEntry.Kind] = [.readPage(url: "https://e.com", title: "T", host: "e.com", slice: .query("q"), bytes: 5),
                                           .searchedWeb(query: "q", results: 3)]
        for kind in kinds {
            let entry = AgentLogEntry(id: 1, kind: kind)
            #expect(try JSONDecoder().decode(AgentLogEntry.self, from: JSONEncoder().encode(entry)) == entry)
        }
    }
}
