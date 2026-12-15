import Foundation
import Testing
@testable import EditRunKit

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    var result: AgentBuildResult
    var compiled: [CompiledPackage]
    init(_ result: AgentBuildResult = .succeeded, compiled: [CompiledPackage] = []) { self.result = result; self.compiled = compiled }
    func build(projectID: UUID) async -> AgentBuildResult { result }
    func buildReport(projectID: UUID) async -> AgentBuildReport { AgentBuildReport(result: result, compiled: compiled) }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func add(_ id: String, _ repo: String = "wordkit") -> ContentBlock {
    call(id, "add_package", #"{"url":"https://github.com/o/\#(repo)"}"#)
}
private func tools(_ blocks: [ContentBlock]) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], packages: FakePackages, builder: FakeBuilder = FakeBuilder(),
                        caps: AgentRunner.Caps = .init()) throws -> (AgentRunner, ScriptedBackend) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("RunnerPkgTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: builder, isKnownSymbol: { _ in true }, packages: packages)
    return (AgentRunner(backend: backend, executor: executor, model: .opus, caps: caps), backend)
}

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

@MainActor @Suite struct AgentRunnerPackageTests {
    @Test func theSixthAddPackageCallGetsTheCapErrorAndFailedCallsCount() async throws {
        let fake = FakePackages()
        fake.addResult = .failure(PackageManagerError("nope"))
        let (runner, backend) = try makeRunner([tools((1...6).map { add("a\($0)") }), done], packages: fake)
        await runner.run(prompt: "x")
        let all = results(backend.requests[1].messages.last)
        #expect(all.count == 6)
        #expect(all.prefix(5).allSatisfy { $0.isError && $0.text.contains("nope") })
        #expect(all[5].isError && all[5].text.contains("\(AgentTools.maxPackageAdds)"))
        #expect(fake.added.count == 5, "the capped call never reaches the manager")
    }

    @Test func anAddedPackageIsLoggedForTheFeed() async throws {
        let fake = FakePackages()
        fake.addResult = .success(installedPackage("WordKit", tag: "1.0.0", license: "MIT"))
        let (runner, _) = try makeRunner([tools([add("a1")]), done], packages: fake)
        await runner.run(prompt: "x")
        #expect(runner.log.contains { $0.kind == .addedPackage(name: "WordKit", tag: "1.0.0", license: "MIT") })
    }

    @Test func theRecordListsEveryPackageOfTheProjectIncludingDependencies() async throws {
        let fake = FakePackages(installed: [installedPackage("TallyKit", tag: "1.1.0", products: ["TallyKit"], isRoot: false)])
        fake.addResult = .success(installedPackage("WordKit", products: ["WordKit"]))
        let (runner, _) = try makeRunner([tools([add("a1")]), done], packages: fake)
        await runner.run(prompt: "x")
        let packages = try #require(runner.makeRecord().packages)
        #expect(packages.map(\.tag) == ["1.1.0", "1.0.0"])
        #expect(packages.map(\.products) == [["TallyKit"], ["WordKit"]])
    }

    @Test func aRunWithoutPackageCallsHasNoPackagesInItsRecord() async throws {
        let (runner, _) = try makeRunner([done], packages: FakePackages())
        await runner.run(prompt: "x")
        #expect(runner.makeRecord().packages == nil)
    }

    @Test func compiledPackagesFromABuildAreLoggedInOrder() async throws {
        let compiled = [CompiledPackage(name: "TallyKit", index: 1, total: 3, milliseconds: 120),
                        CompiledPackage(name: "WordKit", index: 3, total: 3, milliseconds: 80)]
        let (runner, _) = try makeRunner([tools([call("b1", "build", "{}")]), done], packages: FakePackages(),
                                         builder: FakeBuilder(compiled: compiled))
        await runner.run(prompt: "x")
        let rows = runner.log.compactMap { entry -> CompiledPackage? in
            if case .compiledPackage(let name, let index, let total, let ms) = entry.kind {
                CompiledPackage(name: name, index: index, total: total, milliseconds: ms)
            } else { nil }
        }
        #expect(rows == compiled)
    }

    @Test func removingAPackageAfterABuildMakesTheAppNeedRebuilding() async throws {
        let fake = FakePackages(installed: [installedPackage("WordKit")])
        let (runner, _) = try makeRunner([tools([call("b1", "build", "{}")]),
                                          tools([call("r1", "remove_package", #"{"name":"WordKit"}"#)]), done, done],
                                         packages: fake)
        await runner.run(prompt: "x")
        #expect(runner.outcome == .endedWithoutBuild)
    }
}
