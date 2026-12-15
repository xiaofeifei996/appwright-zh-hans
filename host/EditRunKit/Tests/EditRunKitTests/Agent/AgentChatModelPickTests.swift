import Testing
import Foundation
@testable import EditRunKit

private struct FakeBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "m"))

private let opus = ModelRef(provider: .anthropic, id: "claude-opus-5-5")
private let haiku = ModelRef(provider: .anthropic, id: "claude-haiku-5-5")
private let gpt = ModelRef(provider: .openai, id: "gpt-test")

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ModelRef] = []
    func add(_ m: AgentModel) { lock.withLock { items.append(ModelRef(provider: m.provider, id: m.id)) } }
    var all: [ModelRef] { lock.withLock { items } }
}

@MainActor
private func makeChat(store existing: (ProjectStore, Project)? = nil) throws -> (AgentChat, ProjectStore, Project, Seen) {
    let store: ProjectStore, project: Project
    if let existing { (store, project) = existing } else {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ModelPick-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }
    let seen = Seen()
    let backend = ScriptedBackend([done, done])
    let chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                         backend: { seen.add($0); return backend },
                         clock: { Date(timeIntervalSince1970: 5_000) }, prefix: { AgentPrefix(system: "s", tools: []) })
    return (chat, store, project, seen)
}

@MainActor private func savedThread(_ store: ProjectStore, _ project: Project) throws -> AgentThread {
    try AgentThreadCodec.decode(AgentThreadCodec.read(from: AgentChat.threadURL(store: store, projectID: project.id)))
}

@MainActor @Suite struct AgentChatModelPickTests {
    @Test func pickingOnAnEmptyThreadChangesItsModelAndProviderAndPersistsThem() throws {
        let (chat, store, project, _) = try makeChat()
        try chat.newChat(model: opus.id, provider: opus.provider)
        try chat.pickModel(gpt)
        #expect(chat.thread.map { ModelRef(provider: $0.provider, id: $0.model) } == gpt)
        let saved = try savedThread(store, project)
        #expect(ModelRef(provider: saved.provider, id: saved.model) == gpt)
        // A relaunch finds the pick.
        let (again, _, _, _) = try makeChat(store: (store, project))
        try again.load()
        #expect(again.nextRequestModel(selected: nil) == gpt)
    }

    @Test func pickingIsRefusedOnceARequestExists() async throws {
        let (chat, _, _, _) = try makeChat()
        try await chat.send("hi", model: opus.id, provider: opus.provider)
        #expect(!chat.canPickModel)
        #expect(throws: AgentChatError.modelLocked) { try chat.pickModel(haiku) }
        #expect(chat.thread?.model == opus.id)
    }

    @Test func pickingNeverTouchesTheSelectedDefault() throws {
        let (chat, _, _, _) = try makeChat()
        let selected = ModelMetadataTable.resolve(provider: .anthropic, id: opus.id)
        try chat.pickModel(haiku)
        #expect(chat.nextRequestModel(selected: selected) == haiku)
        #expect(selected.id == opus.id)
    }

    @Test func withNoThreadTheFirstSendUsesTheHeldPick() async throws {
        let (chat, store, project, seen) = try makeChat()
        #expect(chat.thread == nil && chat.canPickModel)
        try chat.pickModel(gpt)
        let model = try #require(chat.nextRequestModel(selected: ModelMetadataTable.resolve(provider: .anthropic, id: opus.id)))
        try await chat.send("hi", model: model.id, provider: model.provider)
        #expect(seen.all == [gpt])
        let saved = try savedThread(store, project)
        #expect(ModelRef(provider: saved.provider, id: saved.model) == gpt)
    }

    @Test func newChatStillStartsOnTheGivenDefaultAndDiscardsTheOldPick() throws {
        let (chat, _, _, _) = try makeChat()
        try chat.pickModel(gpt)
        try chat.newChat(model: opus.id, provider: opus.provider)
        #expect(chat.nextRequestModel(selected: nil) == opus)
        try chat.pickModel(haiku)
        try chat.newChat(model: opus.id, provider: opus.provider)
        #expect(chat.nextRequestModel(selected: nil) == opus)
    }
}
