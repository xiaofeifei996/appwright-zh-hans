import Foundation

extension AgentRunStep {
    /// The step as the model and the run text name it: `tap [3] "Add"`, `scroll down`, `type "Juice" into [4]`.
    public var summary: String {
        switch self {
        case .tap(let id, let label): "tap [\(id)] \"\(label)\""
        case .scroll(let id, let label, let direction):
            "scroll \(direction.rawValue)" + (id.map { " in [\($0)]" + (label.map { " \"\($0)\"" } ?? "") } ?? "")
        case .type(let id, let label, let text, let clear):
            "type \"\(text)\" into [\(id)]" + (label.map { " \"\($0)\"" } ?? "") + (clear ? " (cleared first)" : "")
        case .back: "back"
        case .wait(let ms): "wait \(ms) ms"
        case .shot: "shot"
        }
    }
}

extension AgentStepStatus {
    /// What the model reads after `step <n> <summary>:`.
    public var resultText: String {
        switch self {
        case .ok: "ok"
        case .stale: "stale: the element at that id has another label now and no single element has this one. Read the latest list and retry with its id"
        case .notFound: "not found: no element has that id or label"
        case .noEffect: "no effect: the action did nothing visible (the element list didn't change)"
        case .timeout: "no answer in time: the app may be busy or hung; the steps after it were not run"
        case .notRun: "not run"
        case .noAnswer: "no answer: the app's reply couldn't be read"
        }
    }
}

extension AgentAppRunResultText {
    /// `steps:` then, per step, its status and the element list after it, or `same screen as step n` when the list
    /// is the one step n printed; then the screen after the steps, the same way. Nil when the run had no steps.
    static func stepsSection(_ report: AgentAppRunReport) -> String? {
        guard !report.steps.isEmpty else { return nil }
        var lines = ["steps:"]
        var printed: (tree: String, step: Int)?
        func screen(_ tree: String, step: Int) -> String? {
            if let printed, printed.tree == tree { return "same screen as step \(printed.step)" }
            guard let summary = ScreenTree.summary(tree) else { return nil }
            printed = (tree, step)
            return summary
        }
        for (index, result) in report.steps.enumerated() {
            lines.append("step \(index + 1) \(result.step.summary): \(result.status.resultText)")
            if let tree = result.tree, let shown = screen(tree, step: index + 1) { lines.append(shown) }
        }
        if let final = report.finalTree, let shown = screen(final, step: report.steps.count + 1) {
            lines.append(shown.hasPrefix("same screen") ? "after the steps: \(shown)" : "after the steps:\n\(shown)")
        }
        return lines.joined(separator: "\n")
    }
}
