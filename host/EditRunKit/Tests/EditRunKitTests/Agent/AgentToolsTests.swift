import Testing
@testable import EditRunKit

/// Without the iOS SDK the agent can still edit; the tools that compile or run are left out.
@Suite struct AgentToolsTests {
    private static let buildTools: Set<String> = ["build", "run"]

    @Test func buildToolsAbsentWhenSDKMissing() {
        let names = Set(AgentTools.specs(webSearch: true, buildAvailable: false).map(\.name))
        #expect(names.isDisjoint(with: Self.buildTools))
        #expect(names.isSuperset(of: ["write_file", AgentTools.editFileName, "read_file", "list_files"]))
        #expect(AgentTools.specs(webSearch: true, buildAvailable: false).filter { AgentTools.strictToolNames.contains($0.name) }.count
                <= ClaudeRequest.maxStrictTools)
    }

    @Test func buildToolsPresentWithTheSDK() {
        #expect(Set(AgentTools.specs(webSearch: false, buildAvailable: true).map(\.name)).isSuperset(of: Self.buildTools))
        #expect(AgentTools.specs(webSearch: false) == AgentTools.specs(webSearch: false, buildAvailable: true))
    }

    @Test func thePromptSaysBuildingIsUnavailable() {
        let prefix = AgentPrefix.current(webSearch: false, buildAvailable: false)
        #expect(prefix.system.contains("iOS SDK"))
        #expect(!AgentPrefix.current(webSearch: false, buildAvailable: true).system.contains("iOS SDK isn't installed"))
    }
}
