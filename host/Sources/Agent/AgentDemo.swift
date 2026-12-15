import EditRunKit
import Foundation

/// How a `-ui-demo agent-*` scene starts: with the prompt sheet open, or straight into a run.
enum AgentDemoStart {
    case promptSheet(String)
    /// "New with Agent" with this prompt: creates the project, opens it with the chat sheet and sends the prompt.
    case run(String)
    /// Open the Eval screen; `autostart` skips the confirmation and runs the 2-prompt script. `budgetUSD` picks the
    /// budget (one of `AgentEvalView.budgets`), `opensExport` opens the share sheet once the eval has finished and
    /// `confirms` (without `autostart`) opens the "Run the Eval?" alert instead of leaving the intro bare.
    case eval(autostart: Bool, budgetUSD: Int? = nil, opensExport: Bool = false, confirms: Bool = false)
}

/// Screenshot scripts for the agent screens. Every scene replays a `ScriptedBackend` (never the network, never a
/// real key) against the stub builder, whose canned diagnostics turn `let x: Int = "…"` into a compile error.
enum AgentDemo {
    enum Script {
        case running, success, failed, needsKey
        /// Follow-ups on the seeded Weather Card project: one hangs mid-request, one never compiles.
        case chatRunning, chatFailed, chatContextFull
        /// A follow-up the user steers: one hangs on its second turn (added messages stay queued), one gets a message
        /// delivered after its first tool round.
        case chatSteerQueued, chatSteerDelivered
        /// A follow-up that types three long files slowly, then hangs: the live write card streams for about 30 s.
        case chatStreaming
    }

    static let prompt = "A habit tracker with daily streaks and a weekly progress chart"

    /// Delay before each scripted turn, so the log fills in the way a real run does.
    static let pace: Duration = .milliseconds(450)

    @MainActor
    static func kit(_ script: Script, evalScene: UIDemo.Scene? = nil, store: ProjectStore, stub: StubProjectBuilder,
                    documents: URL, background: BackgroundServices? = nil) -> AgentKit {
        let eval = evalScene.map(AgentEvalDemo.init)
        return AgentKit(makeBackend: { _, _ in paced(steps(script), streaming: streaming(script),
                                              typesSlowly: script == .chatStreaming) },
                 makeBuilder: { DemoAgentBuilder(store: store, stub: stub) },
                 launch: {},
                 runsRoot: documents.appendingPathComponent("UIDemo/runs"),
                 evalPrompts: Array(EvalPrompts.all.prefix(2)),
                 // The first app compiles first time; the second fails once, then is fixed. The eval scenes script the rest.
                 makeEvalBackend: { _, _, index in eval?.backend(promptIndex: index) ?? paced(index == 0 ? firstTimeSteps() : steps(.success)) },
                 makeEvalAppRunner: eval.map { demo in { _, runFolder in demo.appRunner(runFolder: runFolder) } },
                 background: background)
    }

    static func paced(_ steps: [ScriptedBackend.Step], streaming: [Int: String] = AgentDemo.streaming,
                              typesSlowly: Bool = false) -> any AgentBackend {
        let inner = typesSlowly ? ScriptedBackend(steps, streamsToolInput: true, chunkDelay: slowTyping) : ScriptedBackend(steps)
        return PacedBackend(inner: inner, pace: pace, streaming: streaming)
    }

    /// Per 80-character chunk of a streamed file: about twelve seconds for each of the long files below.
    private static let slowTyping: Duration = .milliseconds(120)

    private static func streaming(_ script: Script) -> [Int: String] {
        switch script {
        case .chatRunning, .chatSteerQueued, .chatSteerDelivered:
            [2: "The forecast now reshuffles on refresh. I'll check the build, then make the button easier to reach."]
        case .chatStreaming: [:]
        default: streaming
        }
    }

    /// `heavy` makes the first turn cost a few dollars on Opus, so a budget scene crosses its cap after a known run.
    static func firstTimeSteps(heavy: Bool = false) -> [ScriptedBackend.Step] {
        [turn([write("w1", "App.swift", appSwift), write("w2", "ContentView.swift", contentView), build("b1")],
              usage: heavy ? TokenUsage(input: 700_000, output: 40_000, cacheWrite: 3_180)
                  : TokenUsage(input: 2_480, output: 1_960, cacheWrite: 3_180)),
         .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn,
                         usage: TokenUsage(input: 4_900, output: 60, cacheRead: 3_180), servedModel: servedModel))]
    }

    /// Text streamed before each call (by call index), shown in the live row.
    private static let streaming = [
        2: "The streak count is declared as Int but initialised with a string, so ContentView doesn't type-check. "
            + "I'll compute it from the completion dates instead and rebuild.",
    ]

    static func steps(_ script: Script) -> [ScriptedBackend.Step] {
        let opening: [ScriptedBackend.Step] = [
            turn([.text("I'll start with the data model and the app entry point."),
                  write("w1", "App.swift", appSwift), write("w2", "Habit.swift", habitSwift)],
                 usage: TokenUsage(input: 2_310, output: 1_420, cacheWrite: 3_180)),
            turn([write("w3", "ContentView.swift", brokenContentView), build("b1")],
                 usage: TokenUsage(input: 4_060, output: 2_250, cacheRead: 3_180)),
        ]
        switch script {
        case .running:
            return opening + [.hang]
        case .success:
            return opening + [
                turn([write("w4", "ContentView.swift", contentView), build("b2")],
                     usage: TokenUsage(input: 6_720, output: 2_380, cacheRead: 3_180)),
                .turn(AgentTurn(content: [.text("Done: the tracker builds.")], stopReason: .endTurn,
                                usage: TokenUsage(input: 9_150, output: 96, cacheRead: 3_180), servedModel: servedModel)),
            ]
        case .failed:
            let retries = (2...4).map { n in
                turn([write("w\(n + 2)", "ContentView.swift", brokenContentView), build("b\(n)")],
                     usage: TokenUsage(input: 4_000 + n * 2_600, output: 2_100, cacheRead: 3_180))
            }
            return opening + retries
        case .needsKey:
            return [.failure(AgentError.unauthorized)]
        case .chatRunning:
            return [
                turn([.text("I'll read the card first."), read("r1", "ContentView.swift")],
                     usage: TokenUsage(input: 1_240, output: 180, cacheRead: 9_860)),
                turn([write("w1", "ContentView.swift", UIDemo.weatherCardWithRefresh), build("b1")],
                     usage: TokenUsage(input: 2_310, output: 1_640, cacheRead: 11_200)),
                .hang,
            ]
        case .chatSteerQueued:
            return [turn([.text("I'll read the card first."), read("r1", "ContentView.swift")],
                         usage: TokenUsage(input: 1_240, output: 180, cacheRead: 9_860)), .hang]
        case .chatSteerDelivered:
            return [
                turn([.text("I'll read the card first."), read("r1", "ContentView.swift")],
                     usage: TokenUsage(input: 1_240, output: 180, cacheRead: 9_860)),
                turn([write("w1", "ContentView.swift", UIDemo.weatherCardWithRefresh), build("b1")],
                     usage: TokenUsage(input: 2_310, output: 1_640, cacheRead: 11_200)),
                .hang,
            ]
        case .chatStreaming:
            let writes = ["ForecastView.swift", "ForecastModel.swift", "ContentView.swift"].enumerated().map { n, name in
                turn([write("w\(n)", name, longFile(name))],
                     usage: TokenUsage(input: 2_300 + n * 1_900, output: 2_400, cacheRead: 11_200))
            }
            return [turn([.text("I'll read the card first."), read("r1", "ContentView.swift")],
                         usage: TokenUsage(input: 1_240, output: 180, cacheRead: 9_860))] + writes + [.hang]
        case .chatFailed:
            return (1...4).map { n in
                turn([write("w\(n)", "ContentView.swift", UIDemo.weatherCardBroken), build("b\(n)")],
                     usage: TokenUsage(input: 1_800 + n * 2_400, output: 1_900, cacheRead: 9_860))
            }
        case .chatContextFull:
            // 82% of the 1M window trims the history once; 96% on the next turn ends the request as contextFull.
            return [turn([write("w1", "ContentView.swift", UIDemo.weatherCardBroken)], usage: TokenUsage(input: 4_000, output: 900, cacheRead: 816_000)),
                    turn([build("b1")], usage: TokenUsage(input: 3_000, output: 200, cacheRead: 957_000))]
        }
    }

    static let servedModel = DemoModelID.opus

    /// A plausible SwiftUI file about 8 KB long, so its live write card types for about twelve seconds.
    private static func longFile(_ name: String) -> String {
        let type = name.replacingOccurrences(of: ".swift", with: "")
        let rows = (1...120).map { "        Text(\"Row \($0) of the \(type) forecast\").font(.body)" }
        return "import SwiftUI\n\nstruct \(type): View {\n    var body: some View {\n    VStack {\n"
            + rows.joined(separator: "\n") + "\n        }\n    }\n}\n"
    }

    private static func turn(_ content: [ContentBlock], usage: TokenUsage) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: .toolUse, usage: usage, servedModel: servedModel))
    }

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func read(_ id: String, _ name: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name)])
        return .toolUse(id: id, name: "read_file", input: input, rawInput: input.serialized())
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }

    private static let appSwift = """
    import SwiftUI

    @main
    struct HabitsApp: App {
        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }

    """

    private static let habitSwift = """
    import Foundation
    import Observation

    @Observable
    final class Habit: Identifiable {
        let id = UUID()
        var name: String
        var completions: Set<Date> = []
        init(name: String) { self.name = name }
    }

    """

    private static let contentView = """
    import SwiftUI

    struct ContentView: View {
        @State private var habits = [Habit(name: "Read"), Habit(name: "Walk")]

        var body: some View {
            NavigationStack {
                List(habits) { habit in
                    LabeledContent(habit.name, value: "\\(habit.completions.count) days")
                }
                .navigationTitle("Habits")
            }
        }
    }

    """

    private static let brokenContentView = contentView.replacingOccurrences(
        of: "    @State private var habits",
        with: "    let streak: Int = \"3 days\"\n    @State private var habits")
}

/// Paces a scripted backend and streams some text first, like a live turn. Sleeping honours cancellation.
private struct PacedBackend: AgentBackend {
    let inner: ScriptedBackend
    let pace: Duration
    let streaming: [Int: String]

    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        onDelta(.thinking(""))
        try await Task.sleep(for: pace)
        if let text = streaming[inner.requests.count] { onDelta(.text(text)) }
        return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
    }
}

/// The agent's builder in demo scenes: the stub pipeline, so diagnostics and the launch status look real.
@MainActor
private final class DemoAgentBuilder: AgentBuilding {
    private let store: ProjectStore
    private let stub: StubProjectBuilder

    init(store: ProjectStore, stub: StubProjectBuilder) { self.store = store; self.stub = stub }

    func build(projectID: UUID) async -> AgentBuildResult {
        guard let project = try? store.load(projectID) else { return .unavailable("Project not found.") }
        let report = await stub.build(project, onPhase: { _ in })
        return report.succeeded ? .succeeded : .failed(report.diagnostics)
    }
}
