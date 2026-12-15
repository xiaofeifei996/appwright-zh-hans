#if DEBUG
import EditRunKit
import SwiftUI

/// `-ui-demo agent-live-writing|error|fixed|editing`: the chat's live request at four moments, drawn by the production views
/// (`AgentLogView`, the file and build cards, the live header) from a seeded log run through `AgentLogPresentation`.
/// Nothing here reads a runner or the network.
struct AgentLiveProgressDemo: View {
    enum Stage: String { case writing, error, fixed, editing }

    let stage: Stage

    static func stage(from args: [String]) -> Stage? {
        guard let i = args.firstIndex(of: "-ui-demo"), i + 1 < args.count else { return nil }
        let name = args[i + 1]
        guard name.hasPrefix("agent-live-") else { return nil }
        return Stage(rawValue: String(name.dropFirst("agent-live-".count)))
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    AgentPromptRow(prompt: "Add a 5-day forecast with a temperature chart under the current conditions")
                    AgentLogView(rows: rows, stream: streamText, status: status)
                } header: {
                    AgentLiveRequestHeader(number: 2, turn: turn, costUSD: cost, activeSeconds: { _ in elapsed })
                }
                Color.clear.frame(height: 1).listRowBackground(Color.clear).id("demo-bottom")
            }
            .listStyle(.insetGrouped)
            // The real history keeps the newest rows in view; so does the demo, which matters at large text sizes.
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                proxy.scrollTo("demo-bottom", anchor: .bottom)
            }
        }
    }

    // MARK: Moment

    private var turn: Int { stage == .writing ? 3 : (stage == .fixed ? 5 : 4) }
    private var cost: Double { stage == .writing ? 0.04 : (stage == .error ? 0.06 : 0.08) }
    private var elapsed: Double { stage == .writing ? 38 : (stage == .error ? 71 : 94) }

    private var status: String { stage == .writing ? "Writing" : (stage == .fixed ? "Checking the app" : "Fixing the build error") }

    private var streamText: AgentStreamText {
        switch stage {
        case .writing: AgentStreamText().applying(.toolInput(Self.streaming), turn: 3)
        case .editing: AgentStreamText().applying(.toolInput(Self.editing), turn: 4)
        case .error, .fixed: AgentStreamText()
        }
    }

    private var rows: [AgentLogRow] {
        AgentLogPresentation.rows(from: Self.log(for: stage), phase: .thinking(turn: turn), hunks: Self.hunks)
    }

    // MARK: Seed

    private static let streaming = ToolInputPreview(
        index: 2, tool: "write_file", name: "ContentView.swift",
        tailLines: ["        Chart(forecastRows) { day in", "            LineMark(", "                x: .value(\"Day\", day.name),",
                    "                y: .value(\"High\", day.high)"],
        lineCount: 64, isFinal: false)

    /// An `edit_file` call streaming: only the name is read, so the card shows "Editing" and no lines.
    private static let editing = ToolInputPreview(index: 1, tool: AgentTools.editFileName, name: "ContentView.swift",
                                                  tailLines: [], lineCount: 0, isFinal: false)

    private static let usage = TokenUsage(input: 4_200, output: 800)

    private static let forecastNew = """
    struct ForecastRow: View {
        let day: DayForecast
        var body: some View {
            HStack { Text(day.name); Spacer(); Text("\\(day.high)°") }
        }
    }
    """

    private static let contentOld = "    var body: some View {\n        Text(\"Forecast coming soon\")\n    }\n"
    private static let contentNew = "    var body: some View {\n        Chart(forecastRows) { day in\n            LineMark(x: .value(\"Day\", day.name), y: .value(\"High\", day.high))\n        }\n    }\n"
    private static let fixNew = "    private var forecastRows: [DayForecast] { model.days.prefix(5).map { $0 } }\n    var body: some View {\n        Chart(forecastRows) { day in\n            LineMark(x: .value(\"Day\", day.name), y: .value(\"High\", day.high))\n        }\n    }\n"

    /// The hunks the runner would hold in memory, computed by the same `LineDiff`.
    private static let hunks: [Int: [DiffLine]] = [
        6: LineDiff.compute(old: nil, new: forecastNew).hunk,
        9: LineDiff.compute(old: contentOld, new: contentNew).hunk,
        14: LineDiff.compute(old: contentNew, new: fixNew).hunk,
    ]

    private static let error = AgentBuildError(
        file: "ContentView.swift", line: 48, column: 21,
        message: "cannot find 'forecastRows' in scope; did you mean 'ForecastRow'?")

    private static func log(for stage: Stage) -> [AgentLogEntry] {
        var kinds: [AgentLogEntry.Kind] = [
            .turnUsage(turn: 1, usage: usage, costUSD: 0.01),
            .toolCall(name: "design_guide", target: "layout-spacing"), .readDesignGuide(topic: "layout-spacing"),
            .toolCall(name: "read_file", target: "ContentView.swift"),
            .turnUsage(turn: 2, usage: usage, costUSD: 0.02),
            .toolCall(name: "write_file", target: "ForecastRow.swift"),
            .fileWritten(name: "ForecastRow.swift", bytes: 1_240, linesAdded: 38, linesRemoved: 0),
        ]
        if stage != .writing {
            kinds += [
                .turnUsage(turn: 3, usage: usage, costUSD: 0.02),
                .toolCall(name: "write_file", target: "ContentView.swift"),
                .fileWritten(name: "ContentView.swift", bytes: 2_410, linesAdded: 27, linesRemoved: 6),
                .toolCall(name: "build", target: nil),
                .build(succeeded: false, errorCount: 2, errors: [error, AgentBuildError(
                    file: "ContentView.swift", line: 52, column: 9, message: "missing argument label 'id:' in call")]),
            ]
        }
        if stage == .fixed {
            kinds += [
                .turnUsage(turn: 4, usage: usage, costUSD: 0.02),
                .toolCall(name: "write_file", target: "ContentView.swift"),
                .fileWritten(name: "ContentView.swift", bytes: 2_460, linesAdded: 3, linesRemoved: 2),
                .toolCall(name: "build", target: nil),
                .build(succeeded: true, errorCount: 0, errors: nil),
            ]
        }
        return kinds.enumerated().map { AgentLogEntry(id: $0.offset, kind: $0.element) }
    }
}
#endif
