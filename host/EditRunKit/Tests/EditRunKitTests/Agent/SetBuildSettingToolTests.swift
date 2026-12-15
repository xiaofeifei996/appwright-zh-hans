import Testing
import Foundation
@testable import EditRunKit

private func obj(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

private struct StubBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func makeExecutor() throws -> (ProjectToolExecutor, ProjectStore, Project) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("SetBuildSettingTests-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "Tuner")
    return (ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true }),
            store, project)
}

@Suite struct SetBuildSettingToolTests {
    @Test func eachKeyAppliesAndPersists() async throws {
        let (exec, store, project) = try makeExecutor()
        for (key, value) in [(BuildSettings.Key.swiftVersion, "6"), (.optimization, "release"), (.customFlags, "SHOW_X B")] {
            let out = await exec.run(.setBuildSetting(key, value))
            #expect(!out.isError, "\(key)")
            #expect(out.text.contains("The next build uses it."))
        }
        let saved = try store.load(project.id).build
        #expect(saved == BuildSettings(swiftMode: .six, optimization: .release, customFlags: ["SHOW_X", "B"]))
    }

    @Test func strictConcurrencyAppliesInSwiftFive() async throws {
        let (exec, store, project) = try makeExecutor()
        let out = await exec.run(.setBuildSetting(.strictConcurrency, "targeted"))
        #expect(!out.isError)
        #expect(try store.load(project.id).build.strictConcurrency == .targeted)
    }

    @Test func strictConcurrencyInSwiftSixIsRefusedLikeTheDisabledPicker() async throws {
        let (exec, store, project) = try makeExecutor()
        _ = await exec.run(.setBuildSetting(.swiftVersion, "6"))
        let out = await exec.run(.setBuildSetting(.strictConcurrency, "minimal"))
        #expect(out.isError)
        #expect(out.text.contains("Swift 6 mode always uses Complete"))
        #expect(try store.load(project.id).build.strictConcurrency == .minimal)
    }

    @Test func aBadValueIsAnErrorThatNamesTheProblemAndSavesNothing() async throws {
        let (exec, store, project) = try makeExecutor()
        let out = await exec.run(.setBuildSetting(.customFlags, "GOOD 1BAD"))
        #expect(out.isError)
        #expect(out.text.contains("1BAD"))
        #expect(try store.load(project.id).build == .default)
    }

    @Test func settingTheCurrentValueSaysItIsAlreadySet() async throws {
        let (exec, _, _) = try makeExecutor()
        let out = await exec.run(.setBuildSetting(.optimization, "debug"))
        #expect(!out.isError)
        #expect(out.text.contains("already"))
    }

    @Test func replacingFlagsNamesTheOnesThatWereRemoved() async throws {
        let (exec, store, project) = try makeExecutor()
        _ = await exec.run(.setBuildSetting(.customFlags, "A B C"))
        let out = await exec.run(.setBuildSetting(.customFlags, "C D"))
        #expect(!out.isError)
        #expect(out.text.contains("Removed A, B."))
        #expect(try store.load(project.id).build.customFlags == ["C", "D"])
    }

    @Test func addingFlagsWithoutDroppingAnyMentionsNoRemoval() async throws {
        let (exec, _, _) = try makeExecutor()
        _ = await exec.run(.setBuildSetting(.customFlags, "A"))
        let out = await exec.run(.setBuildSetting(.customFlags, "A B"))
        #expect(!out.text.contains("Removed"))
    }

    @Test func theFlagsParameterSaysItReplacesTheList() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "set_build_setting" })
        guard case .object(let props)? = spec.inputSchema["properties"],
              case .object(let value)? = props.first(where: { $0.key == "value" })?.value,
              case .string(let text)? = value.first(where: { $0.key == "description" })?.value else { Issue.record("shape"); return }
        #expect(text.contains("the complete list; replaces the current flags"))
    }

    @Test func validatorBuildsACallFromGoodInput() {
        let call = ToolValidator.validate(name: "set_build_setting", input: obj(#"{"key":"swift_version","value":"6"}"#))
        #expect(call == .success(.setBuildSetting(.swiftVersion, "6")))
    }

    @Test func validatorRejectsAnUnknownKeyAndListsTheKeys() {
        let result = ToolValidator.validate(name: "set_build_setting", input: obj(#"{"key":"other_flags","value":"-Ounchecked"}"#))
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        for key in BuildSettings.Key.allCases { #expect(error.message.contains(key.rawValue)) }
    }

    @Test func validatorRejectsABadValueEarly() {
        for (key, value) in [("swift_version", "7"), ("optimization", "fast"), ("custom_flags", "-DX"), ("strict_concurrency", "max")] {
            let input = JSONValue.object([.init(key: "key", value: .string(key)), .init(key: "value", value: .string(value))])
            guard case .failure = ToolValidator.validate(name: "set_build_setting", input: input) else {
                Issue.record("\(key)=\(value) should fail"); continue
            }
        }
    }

    @Test func theToolIsOfferedButNotStrict() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "set_build_setting" })
        #expect(!AgentTools.strictToolNames.contains("set_build_setting"))
        guard case .object(let props)? = spec.inputSchema["properties"],
              case .object(let key)? = props.first(where: { $0.key == "key" })?.value else { Issue.record("shape"); return }
        let allowed = key.first { $0.key == "enum" }?.value
        #expect(allowed == .array(BuildSettings.Key.allCases.map { .string($0.rawValue) }))
    }

    @Test(arguments: ["sdk_version", "sdkVersion", "sdk", "SDK_VERSION", "ios_sdk"])
    func theAgentCannotChangeTheSDKAndIsToldWhoCan(_ key: String) {
        let result = ToolValidator.validate(name: "set_build_setting", input: obj(#"{"key":"\#(key)","value":"27.3"}"#))
        guard case let .failure(error) = result else { Issue.record("\(key) was accepted"); return }
        #expect(error.message.contains("The iOS SDK can't be changed by the agent"))
        #expect(error.message.contains("Build Settings"))
    }

    @Test func theToolDoesNotAdvertiseAnSDKSetting() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "set_build_setting" })
        #expect(!BuildSettings.Key.allCases.map(\.rawValue).contains { $0.contains("sdk") })
        #expect(!spec.description.contains("sdk_version"))
    }
}
