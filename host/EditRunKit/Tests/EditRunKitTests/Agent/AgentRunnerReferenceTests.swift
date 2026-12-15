import Testing
import Foundation
@testable import EditRunKit

private struct StubGuide: DesignGuideProviding {
    func text(for slug: String) -> String? { slug == "overview" ? "Be native. Use system components." : nil }
}

private final class FakeFetcher: DocsFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []
    private var isSlow: Bool
    init(slow: Bool = false) { isSlow = slow }
    var urls: [URL] { lock.withLock { recorded } }
    func fetch(_ url: URL) async throws -> (status: Int, data: Data) {
        lock.withLock { recorded.append(url) }
        if isSlow { try await Task.sleep(nanoseconds: UInt64.max) }
        if url.absoluteString.contains("missing") { return (404, Data()) }
        return (200, Data(#"{"metadata":{"title":"List","modules":[{"name":"FakeKit"}]},"abstract":[{"type":"text","text":"Rows."}]}"#.utf8))
    }
}

private final class NoCache: DocsCaching, @unchecked Sendable {
    func get(_ path: String) -> DocsPage? { nil }
    func put(_ path: String, _ page: DocsPage) {}
}

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func guide(_ id: String, _ topic: String = "overview") -> ContentBlock { call(id, "design_guide", #"{"topic":"\#(topic)"}"#) }
private func docs(_ id: String, _ path: String = "documentation/swiftui/list") -> ContentBlock { call(id, "apple_docs", #"{"path":"\#(path)"}"#) }
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], fetcher: FakeFetcher = FakeFetcher(), withReference: Bool = true)
    throws -> (AgentRunner, ScriptedBackend) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("RefTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true })
    let reference = withReference
        ? AgentReference(guide: StubGuide(), docs: AppleDocsLookup(fetcher: fetcher, cache: NoCache())) : nil
    return (AgentRunner(backend: backend, executor: executor, model: .opus, reference: reference), backend)
}

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

@MainActor @Suite struct AgentRunnerReferenceTests {
    @Test func theGuideTextReachesTheToolResultAndIsCounted() async throws {
        let (runner, backend) = try makeRunner([tools(guide("g1")), done])
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result == ("g1", "Be native. Use system components.", false))
        #expect(runner.designGuideReads == 1)
        #expect(runner.log.contains { $0.kind == .readDesignGuide(topic: "overview") })
    }

    @Test func anUnknownTopicIsAnErrorListingTheTopicsAndIsNotCounted() async throws {
        let (runner, backend) = try makeRunner([tools(guide("g1", "bogus")), done])
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result.isError)
        #expect(result.text.contains("Unknown topic \"bogus\". Topics: overview"))
        #expect(runner.designGuideReads == 0)
    }

    @Test func aDocsPageReachesTheToolResultAndIsLogged() async throws {
        let (runner, backend) = try makeRunner([tools(docs("d1")), done])
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(!result.isError)
        #expect(result.text.contains("List"))
        #expect(runner.docsLookups == 1)
        #expect(runner.log.contains { $0.kind == .lookedUpDocs(path: "documentation/swiftui/list", label: "FakeKit › List") })
    }

    @Test func aFailedLookupIsAnErrorResultThatStillCounts() async throws {
        let (runner, backend) = try makeRunner([tools(docs("d1", "documentation/swiftui/missing")), done])
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result.isError)
        #expect(result.text.contains("Couldn't load documentation/swiftui/missing (404)"))
        #expect(runner.docsLookups == 1)
    }

    @Test func theSeventhDocsLookupGetsTheCapErrorAndTheFetcherRanSixTimes() async throws {
        let fetcher = FakeFetcher()
        let steps = (1...7).map { tools(docs("d\($0)")) } + [done]
        let (runner, backend) = try makeRunner(steps, fetcher: fetcher)
        await runner.run(prompt: "x")
        let seventh = try #require(results(backend.requests[7].messages.last).first)
        #expect(seventh.isError)
        #expect(seventh.text == AgentRunner.docsCapReached(6))
        #expect(fetcher.urls.count == 6)
        #expect(runner.docsLookups == 6)
    }

    @Test func withoutAReferenceBothToolsReturnTheUnavailableError() async throws {
        let (runner, backend) = try makeRunner([tools(guide("g1"), docs("d1")), done], withReference: false)
        await runner.run(prompt: "x")
        let rows = results(backend.requests[1].messages.last)
        #expect(rows.map { $0.text } == [AgentRunner.referenceUnavailable, AgentRunner.referenceUnavailable])
        #expect(rows.allSatisfy { $0.isError })
    }

    @Test func cancellingDuringASlowFetchEndsCancelledWithAValidThread() async throws {
        let fetcher = FakeFetcher(slow: true)
        let (runner, _) = try makeRunner([tools(docs("d1")), done], fetcher: fetcher)
        runner.start(prompt: "x")
        for _ in 0..<100_000 where fetcher.urls.isEmpty { await Task.yield() }
        #expect(fetcher.urls.count == 1)
        runner.cancel()
        for _ in 0..<100_000 where !runner.isFinished { await Task.yield() }
        #expect(runner.outcome == .cancelled)
        let last = try #require(runner.messages.last)
        #expect(last.role == .user)
        #expect(results(last).map { $0.id } == ["d1"])
    }

    @Test func theCountersSurviveAResumeThroughProgress() async throws {
        let (first, _) = try makeRunner([tools(guide("g1"), docs("d1")), done])
        await first.run(prompt: "x")
        let progress = first.progress
        #expect(progress.designGuideReads == 1 && progress.docsLookups == 1)

        let decoded = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONEncoder().encode(progress))
        let (second, _) = try makeRunner([tools(docs("d2")), done, done])
        let thread = [AgentMessage(role: .user, content: [.text("go on")])]
        await second.run(resuming: thread, progress: decoded, prompt: "x")
        #expect(second.docsLookups == 2)
        #expect(second.designGuideReads == 1)
    }

    @Test func aResumeAtTheCapKeepsRefusing() async throws {
        let (runner, backend) = try makeRunner([tools(docs("d1")), done])
        var progress = AgentRunner.Progress()
        progress.docsLookups = 6
        await runner.run(resuming: [AgentMessage(role: .user, content: [.text("go on")])], progress: progress, prompt: "x")
        #expect(results(backend.requests[1].messages.last).first?.text == AgentRunner.docsCapReached(6))
    }

    @Test func aProgressSavedBeforeGuidanceExistedDecodesWithZeroCounts() throws {
        let data = try JSONEncoder().encode(AgentRunner.Progress())
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "designGuideReads"); object.removeValue(forKey: "docsLookups")
        let old = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.designGuideReads == 0 && old.docsLookups == 0)
    }
}
