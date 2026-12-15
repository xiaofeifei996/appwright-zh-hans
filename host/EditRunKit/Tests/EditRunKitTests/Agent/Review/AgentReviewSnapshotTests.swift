import Testing
import Foundation
@testable import EditRunKit

private final class OKBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func turn(_ blocks: [ContentBlock], _ stop: StopReason) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: stop, usage: TokenUsage(input: 10, output: 5), servedModel: "claude-sonnet-5-5"))
}
private func say(_ text: String) -> ScriptedBackend.Step { turn([.text(text)], .endTurn) }
private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ contents: String) -> ScriptedBackend.Step {
    turn([call("w", "write_file", #"{"name":"ContentView.swift","contents":"\#(contents)"}"#)], .toolUse)
}
private let build = turn([call("b", "build", "{}")], .toolUse)
private let fail: ScriptedBackend.Step = .failure(AgentError.http(status: 500, body: "server broke"))
private let model = "claude-sonnet-5-5"

@MainActor
private struct Rig {
    let store: ProjectStore
    let project: Project
    var snapshots: AgentSnapshotStore { AgentSnapshotStore(store: store, projectID: project.id) }

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ReviewSnapTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }

    func chat(_ steps: [ScriptedBackend.Step]) -> AgentChat {
        let backend = ScriptedBackend(steps)
        return AgentChat(store: store, projectID: project.id, builder: OKBuilder(), isKnownSymbol: { _ in true },
                         backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 9_000) })
    }
}

@MainActor @Suite struct AgentReviewSnapshotTests {
    @Test func aRequestThatWritesAFileRecordsItsStartAndEndSources() async throws {
        let rig = try Rig()
        let original = try rig.store.read(file: "ContentView.swift", in: rig.project.id)
        let chat = rig.chat([write("// v2"), build, say("Done.")])
        let summary = try await chat.send("Change it", model: model)

        let id = try #require(summary.snapshotID)
        let start = try #require(try rig.snapshots.sources(id: id))
        let end = try #require(try rig.snapshots.endSources(id: id))
        #expect(start.files["ContentView.swift"] == original)
        #expect(end.files["ContentView.swift"] == "// v2")
        #expect(end.order == start.order)
        #expect(chat.thread?.requests.last?.snapshotID == id)
    }

    @Test func anAnswerOnlyRequestRecordsNoEnd() async throws {
        let rig = try Rig()
        let chat = rig.chat([say("It is fine.")])
        let summary = try await chat.send("What does it do?", model: model)

        let id = try #require(summary.snapshotID)
        #expect(try rig.snapshots.endSources(id: id) == nil)
        #expect(try rig.snapshots.sources(id: id) != nil)
    }

    @Test func aRetriedRequestKeepsItsSnapshotAndRecordsTheEndAfterTheRetry() async throws {
        let rig = try Rig()
        let chat = rig.chat([write("// v2"), fail, build, say("Done.")])
        let failed = try await chat.send("Change it", model: model)
        #expect(failed.outcome == "api_error")
        let id = try #require(failed.snapshotID)

        let retried = try await chat.retryFailed()
        #expect(retried.snapshotID == id)
        #expect(try rig.snapshots.endSources(id: id)?.files["ContentView.swift"] == "// v2")
    }

    @Test func undoRemovesTheStartAndTheEndTogether() async throws {
        let rig = try Rig()
        let chat = rig.chat([write("// v2"), build, say("Done.")])
        let id = try #require(try await chat.send("Change it", model: model).snapshotID)
        try chat.undo()

        #expect(try rig.snapshots.sources(id: id) == nil)
        #expect(try rig.snapshots.endSources(id: id) == nil)
    }

    @Test func pruningRemovesTheEndWithItsSnapshot() async throws {
        let rig = try Rig()
        let chat = rig.chat([write("// v2"), build, say("Done."), say("Fine.")])
        let first = try #require(try await chat.send("Change it", model: model).snapshotID)
        try await chat.send("And now?", model: model)
        try rig.snapshots.prune(keepAgent: 1)

        #expect(try rig.snapshots.sources(id: first) == nil)
        #expect(try rig.snapshots.endSources(id: first) == nil)
    }

    @Test func theEndIsInvisibleToRestoreAndDiffCount() async throws {
        let rig = try Rig()
        let chat = rig.chat([write("// v2"), build, say("Done.")])
        let id = try #require(try await chat.send("Change it", model: model).snapshotID)

        #expect(rig.snapshots.available() == [id])
        #expect(try rig.snapshots.diffCount(id: id) == 1)  // ContentView.swift only
        let result = try rig.snapshots.restore(id: id)
        #expect(!result.order.contains(".end"))
        #expect(try rig.store.load(rig.project.id).fileOrder == result.order)
        #expect(try rig.snapshots.endSources(id: id) != nil)
    }
}
