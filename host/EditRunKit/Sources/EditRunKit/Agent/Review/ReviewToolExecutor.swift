import Foundation

/// The reviewer's read-only tools, answered from the sources a request left behind, never from the live project: a
/// review of an older request sees that request's code. Anything that isn't a read is refused, so the reviewer can't
/// write, build, run, ask or reach the network even if it tries.
public struct ReviewToolExecutor: Sendable {
    public static let readOnlyToolNames: [String] = ["list_files", "read_file", AgentTools.grepFilesName]

    private let sources: AgentSnapshotStore.Sources

    public init(sources: AgentSnapshotStore.Sources) { self.sources = sources }

    public func execute(name: String, input: JSONValue?) -> ToolOutcome {
        guard Self.readOnlyToolNames.contains(name) else {
            return ToolOutcome(text: "\"\(name)\" is not available in review: you can only read the project. Use "
                               + (Self.readOnlyToolNames + [ReviewFindings.toolName]).joined(separator: ", ") + ".", isError: true)
        }
        switch ToolValidator.validate(name: name, input: input) {
        case .failure(let error): return ToolOutcome(text: error.message, isError: true)
        case .success(let call): return run(call)
        }
    }

    private func run(_ call: ToolCall) -> ToolOutcome {
        switch call {
        case .listFiles:
            return ToolOutcome(text: sources.order.isEmpty ? "(no files)" : sources.order.joined(separator: "\n"), isError: false)
        case .readFile(let name):
            guard let text = sources.files[name] else {
                return ToolOutcome(text: "No file named \"\(name)\". Call list_files for the names.", isError: true)
            }
            return ToolOutcome(text: text, isError: false)
        case .grepFiles(let query):
            let searchable = sources.order.compactMap { name in sources.files[name].map { GrepSource(name: name, text: $0) } }
            switch GrepFiles.search(query, in: searchable) {
            case .success(let result): return ToolOutcome(text: result.render(), isError: false)
            case .failure(let error): return ToolOutcome(text: error.message, isError: true)
            }
        default:
            return ToolOutcome(text: "That tool is not available in review.", isError: true)
        }
    }
}

/// What the reviewer is offered: the read-only tools, with the same specs the agent has, and `report_findings`.
public enum ReviewTools {
    public static var specs: [ToolSpec] {
        AgentTools.specs.filter { ReviewToolExecutor.readOnlyToolNames.contains($0.name) } + [ReviewFindings.spec]
    }
}
