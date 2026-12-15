import Testing
import Foundation
@testable import EditRunKit

private struct NoBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private final class FakeDownloader: AssetDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(url: String, name: String)] = []
    var result: AssetDownloadResult
    init(_ result: AssetDownloadResult = .downloaded(name: "photo.jpg", bytes: 1_258_291, host: "upload.wikimedia.org")) { self.result = result }
    var callCount: Int { lock.withLock { calls.count } }
    func download(url: String, name: String, into store: ProjectAssetStore, swiftFiles: [String],
                  executableName: String?) async -> AssetDownloadResult {
        lock.withLock { calls.append((url, name)) }
        return result
    }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func download(_ id: String) -> ContentBlock {
    call(id, "download_asset", #"{"url":"https://upload.wikimedia.org/p.jpg","name":"photo.jpg"}"#)
}
private func writeAsset(_ id: String, _ name: String = "data.json", _ body: String = "{}") -> ContentBlock {
    call(id, "write_asset", #"{"name":"\#(name)","contents":\#(JSONValue.string(body).serialized())}"#)
}
private func tools(_ blocks: [ContentBlock]) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], downloader: (any AssetDownloading)?,
                        caps: AgentRunner.Caps = .init()) throws -> (AgentRunner, ScriptedBackend, ProjectAssetStore) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("RunnerAssetTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: NoBuilder(), isKnownSymbol: { _ in true })
    return (AgentRunner(backend: backend, executor: executor, model: .opus, caps: caps, assets: downloader),
            backend, store.assetStore(for: project.id))
}

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

@MainActor @Suite struct AgentRunnerAssetTests {
    @Test func theEleventhDownloadCallGetsTheCapErrorAfterTenResults() async throws {
        let downloader = FakeDownloader()
        let calls = (1...11).map { download("d\($0)") }
        let (runner, backend, _) = try makeRunner([tools(calls), done], downloader: downloader)
        await runner.run(prompt: "x")
        let all = results(backend.requests[1].messages.last)
        #expect(all.count == 11)
        #expect(all.prefix(10).allSatisfy { !$0.isError && $0.text == "Downloaded photo.jpg (1.2 MB) from upload.wikimedia.org." })
        #expect(all[10].isError && all[10].text.contains("10 downloads"))
        #expect(downloader.callCount == 10)
        #expect(runner.progress.downloadCalls == 10)
    }

    @Test func failedDownloadsCountTowardTheCapToo() async throws {
        let downloader = FakeDownloader(.failed("Download blocked: example.com resolves to a private address."))
        let (runner, backend, _) = try makeRunner([tools((1...11).map { download("d\($0)") }), done], downloader: downloader)
        await runner.run(prompt: "x")
        let all = results(backend.requests[1].messages.last)
        #expect(all.prefix(10).allSatisfy { $0.isError && $0.text.contains("private address") })
        #expect(downloader.callCount == 10)
        #expect(runner.log.contains { if case .toolError(let name, _) = $0.kind { name == "download_asset" } else { false } })
    }

    @Test func aNilDownloaderGivesTheUnavailableText() async throws {
        let (runner, backend, _) = try makeRunner([tools([download("d1")]), done], downloader: nil)
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result == ("d1", "Downloads aren't available here.", true))
    }

    @Test func aDownloadIsLoggedWithItsHostAndBytesAndMarksTheBuildStale() async throws {
        // The second `done` answers the runner's nudge to build.
        let (runner, _, _) = try makeRunner([tools([download("d1")]), done, done], downloader: FakeDownloader())
        await runner.run(prompt: "x")
        #expect(runner.log.contains { $0.kind == .assetDownloaded(name: "photo.jpg", bytes: 1_258_291, host: "upload.wikimedia.org") })
        // No build happened after the asset arrived, so the run can't end as a success.
        #expect(runner.outcome == .endedWithoutBuild)
    }

    @Test func writtenAndDeletedAssetsAreLoggedAndRecorded() async throws {
        let (runner, _, assets) = try makeRunner([
            tools([writeAsset("w1"), writeAsset("w2", "cards.csv", "a,b"), call("x1", "delete_file", #"{"name":"cards.csv"}"#)]), done],
            downloader: FakeDownloader())
        await runner.run(prompt: "x")
        #expect(runner.log.contains { $0.kind == .assetWritten(name: "data.json", bytes: 2, linesAdded: 1, linesRemoved: 0) })
        #expect(runner.log.contains { $0.kind == .assetDeleted(name: "cards.csv") })
        #expect(assets.list().map(\.name) == ["data.json"])
        let record = runner.makeRecord()
        #expect(record.assetsWritten == [AssetWriteRecord(name: "data.json", bytes: 2), AssetWriteRecord(name: "cards.csv", bytes: 3)])
        #expect(record.downloads == nil)
    }

    @Test func downloadsReachTheRecordAndTheCounterSurvivesAResume() async throws {
        let (runner, _, _) = try makeRunner([tools([download("d1")]), done], downloader: FakeDownloader())
        await runner.run(prompt: "x")
        #expect(runner.makeRecord().downloads == [AssetDownloadRecord(host: "upload.wikimedia.org", bytes: 1_258_291, name: "photo.jpg")])
        let progress = runner.progress
        let again = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONEncoder().encode(progress))
        #expect(again.downloadCalls == 1)
    }

    @Test func progressWithoutDownloadCallsDecodes() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AgentRunner.Progress())) as! [String: Any]
        json.removeValue(forKey: "downloadCalls")
        let decoded = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.downloadCalls == 0)
    }
}
