import EditRunKit
import Foundation

/// The spike's backend: the scripted turns, each delayed, with one keyless `GET https://api.anthropic.com/` per
/// turn. The GET carries no key and no user data; any HTTP status (404 is expected) proves the network works.
struct DelayingBackend: AgentBackend {
    let inner: ScriptedBackend
    let delay: Duration
    let log: BackgroundSpikeLog

    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        await probe()
        try await Task.sleep(for: delay)
        return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
    }

    private func probe() async {
        let started = Date()
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/")!, timeoutInterval: 10)
        request.httpMethod = "GET"
        do {
            let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            log.record(.networkProbe, value: Date().timeIntervalSince(started), detail: "HTTP \(status)")
        } catch {
            log.record(.networkProbe, value: Date().timeIntervalSince(started), detail: "error \((error as NSError).code)")
        }
    }
}

/// Scripted turns: a first turn writing the app, `rounds` rounds of write + build, an end turn; then a second
/// request (write + build, end turn) for after the pause.
enum BackgroundSpikeScript {
    static let prompts = ["Background spike: build the counter, round after round", "Background spike: one more build after the pause"]

    static func steps(rounds: Int) -> [ScriptedBackend.Step] {
        var steps = [turn([write("a0", "App.swift", appSwift), write("c0", "ContentView.swift", contentView(0)), build("b0")])]
        steps += (1...max(rounds, 1)).map { i in turn([write("c\(i)", "ContentView.swift", contentView(i)), build("b\(i)")]) }
        steps.append(done("Spike request 1 done."))
        steps.append(turn([write("cz", "ContentView.swift", contentView(9_999)), build("bz")]))
        steps.append(done("Spike request 2 done."))
        return steps
    }

    private static let appSwift = """
    import SwiftUI

    @main
    struct SpikeApp: App {
        var body: some Scene { WindowGroup { ContentView() } }
    }

    """

    /// A view with `functionCount` distinct functions, so each round is a real recompile rather than a one-line edit.
    private static let functionCount = 120

    private static func contentView(_ round: Int) -> String {
        let functions = (0..<functionCount).map { i in
            "    func f\(i)(_ x: Int) -> Int { [x, \(i + round), x * \(i + 2)].map { $0 &+ \(round) }.reduce(0, +) }"
        }.joined(separator: "\n")
        return """
        import SwiftUI

        struct ContentView: View {
        \(functions)
            var body: some View { Text("Spike round \(round): \\(f0(1) + f\(functionCount - 1)(2))") }
        }

        """
    }

    private static func turn(_ content: [ContentBlock]) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: .toolUse, usage: TokenUsage(input: 100, output: 100),
                        servedModel: DemoModelID.opus))
    }

    private static func done(_ text: String) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: [.text(text)], stopReason: .endTurn, usage: TokenUsage(input: 100, output: 20),
                        servedModel: DemoModelID.opus))
    }

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }
}

/// The real build pipeline, timed. It never launches the built app.
@MainActor
final class TimingBuilder: AgentLaunchBuilding {
    private let inner: AgentBuildAdapter
    private let log: BackgroundSpikeLog

    init(inner: AgentBuildAdapter, log: BackgroundSpikeLog) { self.inner = inner; self.log = log }

    func build(projectID: UUID) async -> AgentBuildResult {
        let started = Date()
        let result = await inner.build(projectID: projectID)
        log.record(.buildFinished, value: Date().timeIntervalSince(started), detail: "\(result)".prefix(80).description)
        return result
    }

    func beginRequest() { inner.beginRequest() }
    func launchRequestBuild() async -> Bool { false }
}
