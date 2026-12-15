import Testing
@testable import EditRunKit

@Suite struct ReviewToolExecutorTests {
    private let executor = ReviewToolExecutor(sources: AgentSnapshotStore.Sources(
        order: ["ContentView.swift", "Model.swift"],
        files: ["ContentView.swift": "struct ContentView {\n    var body = 1\n}\n", "Model.swift": "let answer = 42\n"]))

    private func run(_ name: String, _ json: String = "{}") throws -> ToolOutcome {
        executor.execute(name: name, input: try JSONValue.parse(json))
    }

    @Test func listFilesAnswersInProjectOrder() throws {
        let outcome = try run("list_files")
        #expect(!outcome.isError && outcome.text == "ContentView.swift\nModel.swift")
    }

    @Test func readFileReturnsTheSnapshotText() throws {
        #expect(try run("read_file", #"{"name":"Model.swift"}"#).text == "let answer = 42\n")
    }

    @Test func readingAMissingFileIsAnError() throws {
        let outcome = try run("read_file", #"{"name":"Nope.swift"}"#)
        #expect(outcome.isError && outcome.text.contains("Nope.swift"))
    }

    @Test func grepFindsLinesInTheSnapshot() throws {
        let outcome = try run("grep_files", #"{"pattern":"answer"}"#)
        #expect(!outcome.isError && outcome.text == "Model.swift:1: let answer = 42")
    }

    @Test func aBadGrepInputIsAnErrorTheModelCanActOn() throws {
        #expect(try run("grep_files", #"{"pattern":""}"#).isError)
    }

    @Test(arguments: ["write_file", "delete_file", "build", "run", "set_app_icon", "ask_user", "web_search", "nonsense"])
    func everyOtherToolIsRefusedAndChangesNothing(name: String) throws {
        let outcome = try run(name, #"{"name":"ContentView.swift","contents":"x"}"#)
        #expect(outcome.isError && outcome.text.contains("not available in review"))
        #expect(outcome.effect == .none)
        #expect(try run("read_file", #"{"name":"ContentView.swift"}"#).text.hasPrefix("struct ContentView"))
    }
}
