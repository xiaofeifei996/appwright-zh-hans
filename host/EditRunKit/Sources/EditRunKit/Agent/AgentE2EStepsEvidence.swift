import Foundation

/// What the `-agent-steps-e2e` run left behind (P-11), and whether it shows the agent driving the fixture app: the four
/// `run` results the backend was sent, the step counts the feed kept, and what the check banner showed meanwhile.
public struct AgentE2EStepsEvidence: Codable, Equatable, Sendable {
    /// One `run` call's `tool_result` as the backend received it: its text blocks joined by newlines, and its images.
    public struct Call: Codable, Equatable, Sendable {
        public let text: String
        public let images: Int
        public init(text: String, images: Int) { self.text = text; self.images = images }
    }

    /// `run(seconds: 2, screenshot: true)`: the launch screen's numbered element list.
    public let launch: Call?
    /// Tap Milk, Done, Remind, shot, back.
    public let flow: Call?
    /// Type Juice, Add, scroll, Delete all, shot, tap the alert's Cancel, then a tap whose label is wrong.
    public let form: Call?
    /// A run whose app logs and then blocks its main thread for three seconds.
    public let hang: Call?
    /// The number of steps on each run row in the feed, in order (0 for a run without steps).
    public let feedStepCounts: [Int]
    /// The step numbers the check banner showed while the agent drove the app.
    public let drivingSteps: [Int]
    /// Samples taken while the banner showed a step but touches weren't blocked.
    public let drivingUnblockedSamples: Int
    /// Each guest launch's `agentAccessibility`, in order.
    public let accessibilityLaunches: [Bool]
    /// Each guest launch's `agentCheck` (logs, hangs and memory watched), in order.
    public let diagnosticsLaunches: [Bool]

    public init(launch: Call?, flow: Call?, form: Call?, hang: Call?, feedStepCounts: [Int], drivingSteps: [Int],
                drivingUnblockedSamples: Int, accessibilityLaunches: [Bool], diagnosticsLaunches: [Bool]) {
        self.launch = launch; self.flow = flow; self.form = form; self.hang = hang; self.feedStepCounts = feedStepCounts
        self.drivingSteps = drivingSteps; self.drivingUnblockedSamples = drivingUnblockedSamples
        self.accessibilityLaunches = accessibilityLaunches; self.diagnosticsLaunches = diagnosticsLaunches
    }

    /// The screenshot run and the two steps runs read elements; the hang run doesn't, and neither does the launch the
    /// request leaves running for the user.
    public static let expectedAccessibilityLaunches = [true, true, true, false, false]
    /// All four check runs watch logs, hangs and memory; the user's launch doesn't.
    public static let expectedDiagnosticsLaunches = [true, true, true, true, false]

    /// The fixture's 3 s hang is measured ping to pong at 250 ms granularity, so it may read a little short.
    public static let minimumHangSeconds = 2.5
    public static let flowStepCount = 5
    public static let formStepCount = 7
    public static let imagesPerStepsRun = 2

    /// The `tool_result` for `toolUseID` in the first request that carries it; nil when none does.
    public static func call(requests: [[AgentMessage]], toolUseID: String) -> Call? {
        for block in requests.flatMap({ $0.flatMap(\.content) }) {
            switch block {
            case .toolResult(let id, let text, _, _, _) where id == toolUseID:
                // Sent without images (a result with pictures goes out expanded, as below).
                return Call(text: text, images: 0)
            case .opaque(let json) where json["tool_use_id"]?.stringValue == toolUseID:
                guard case .array(let parts)? = json["content"] else { continue }
                let texts = parts.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }
                return Call(text: texts.joined(separator: "\n"), images: parts.filter { $0["type"]?.stringValue == "image" }.count)
            default:
                continue
            }
        }
        return nil
    }

    public var reasons: [String] {
        launchReasons + flowReasons + formReasons + hangReasons + feedReasons + accessibilityReasons + diagnosticsReasons
    }

    private var accessibilityReasons: [String] {
        accessibilityLaunches == Self.expectedAccessibilityLaunches ? []
            : ["the launches asked for accessibility \(accessibilityLaunches), expected \(Self.expectedAccessibilityLaunches)"]
    }

    private var diagnosticsReasons: [String] {
        diagnosticsLaunches == Self.expectedDiagnosticsLaunches ? []
            : ["the launches started diagnostics \(diagnosticsLaunches), expected \(Self.expectedDiagnosticsLaunches)"]
    }

    private var launchReasons: [String] {
        guard let launch else { return ["no result for the launch run"] }
        return launch.text.range(of: #"\[\d+\] "#, options: .regularExpression) == nil
            ? ["the launch run's element list has no [n] ids"] : []
    }

    private var flowReasons: [String] {
        guard let flow else { return ["no result for the flow run"] }
        var reasons = Self.imageReasons(flow, run: "flow")
        let steps = Self.steps(in: flow.text)
        reasons += Self.statusReasons(steps, expected: Self.flowStepCount, run: "flow")
        guard steps.count == Self.flowStepCount else { return reasons }
        if !steps[0].tree.contains(#"Toggle "Done""#) { reasons.append("the tree after flow step 1 has no Toggle \"Done\"") }
        if Self.value(of: "Done", in: steps[0].tree) == Self.value(of: "Done", in: steps[1].tree) {
            reasons.append("Done didn't flip at flow step 2")
        }
        if Self.value(of: "Remind", in: steps[1].tree) == Self.value(of: "Remind", in: steps[2].tree) {
            reasons.append("Remind didn't flip at flow step 3")
        }
        if !steps[4].tree.contains(#""Milk""#) { reasons.append("the list isn't back after flow step 5 (back)") }
        return reasons
    }

    private var formReasons: [String] {
        guard let form else { return ["no result for the form run"] }
        var reasons = Self.imageReasons(form, run: "form")
        let steps = Self.steps(in: form.text)
        // The last two are the alert's Cancel (alert buttons are a device-only unknown: reported, not asserted) and the
        // deliberate miss checked below.
        reasons += Self.statusReasons(Array(steps.dropLast(2)), expected: Self.formStepCount - 2, run: "form")
        guard steps.count == Self.formStepCount else {
            return reasons + ["the form run answered \(steps.count) steps, expected \(Self.formStepCount)"]
        }
        // Alert buttons may not work in-process; when they don't, the agent must be told "no effect", nothing else.
        let cancel = steps[5].header
        if !(cancel.hasSuffix(": ok") || cancel.contains(": no effect")) { reasons.append("form \(cancel) should be ok or no effect") }
        if !steps.contains(where: { $0.tree.contains("Juice") }) { reasons.append("Juice never appeared in the form run's trees") }
        let alert = steps[3].tree
        if !alert.contains("Delete all?") || alert.contains(#""Milk""#) {
            reasons.append("the alert's tree after form step 4 isn't the alert alone")
        }
        let last = steps[6].header
        if !(last.contains(": stale") || last.contains(": not found")) {
            reasons.append("the form run's last step should miss (stale or not found): \(last)")
        }
        return reasons
    }

    private var hangReasons: [String] {
        guard let hang else { return ["no result for the hang run"] }
        var reasons: [String] = []
        if !hang.text.contains("fixture launched") { reasons.append("the hang run's Logs don't contain \"fixture launched\"") }
        let longest = hang.text.firstMatch(of: #/hangs: \d+, longest (\d+\.\d) s/#).flatMap { Double($0.1) }
        if (longest ?? 0) < Self.minimumHangSeconds {
            reasons.append("the hang run reported \(longest.map { "a longest hang of \($0) s" } ?? "no hang"), expected ≥ \(Self.minimumHangSeconds) s")
        }
        return reasons
    }

    private var feedReasons: [String] {
        var reasons: [String] = []
        let expected = [Self.flowStepCount, Self.formStepCount]
        if feedStepCounts.filter({ $0 > 0 }) != expected {
            reasons.append("the feed's run rows had steps \(feedStepCounts), expected \(expected) among them")
        }
        if drivingSteps.isEmpty { reasons.append("the check banner never showed a step") }
        if drivingUnblockedSamples > 0 { reasons.append("touches weren't blocked in \(drivingUnblockedSamples) samples while steps ran") }
        return reasons
    }

    // MARK: Parsing the run text

    private struct Step { let header: String; let tree: String }

    /// The `steps:` section's `step <n> …` lines, each with the element list printed under it.
    private static func steps(in text: String) -> [Step] {
        var steps: [Step] = []
        var header: String?
        var tree: [String] = []
        func flush() { if let header { steps.append(Step(header: header, tree: tree.joined(separator: "\n"))) } }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("step "), line.range(of: #"^step \d+ "#, options: .regularExpression) != nil {
                flush(); header = line; tree = []
            } else if line.hasPrefix("after the steps") {
                flush(); header = nil; tree = []
            } else if header != nil {
                tree.append(line)
            }
        }
        flush()
        return steps
    }

    private static func statusReasons(_ steps: [Step], expected: Int, run: String) -> [String] {
        var reasons = steps.count >= expected ? [] : ["the \(run) run answered \(steps.count) steps, expected \(expected)"]
        for step in steps where !step.header.hasSuffix(": ok") { reasons.append("\(run) \(step.header)") }
        return reasons
    }

    private static func imageReasons(_ call: Call, run: String) -> [String] {
        call.images == imagesPerStepsRun ? [] : ["the \(run) run sent \(call.images) images, expected \(imagesPerStepsRun)"]
    }

    /// The `= "<value>"` of the element labelled `label`, or nil.
    private static func value(of label: String, in tree: String) -> String? {
        tree.split(separator: "\n").first { $0.contains("\"\(label)\"") }
            .flatMap { $0.firstMatch(of: #/ = "([^"]*)"/#).map { String($0.1) } }
    }
}
