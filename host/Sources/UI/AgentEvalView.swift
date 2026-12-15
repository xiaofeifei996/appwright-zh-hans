import EditRunKit
import SwiftUI
import UIKit

/// The eval: the fixed prompt set, run one after another (and again per repetition) in fresh projects, each built by
/// the agent as a real chat and launched by its final check, then a summary and an export. Starting asks for
/// confirmation with a cost estimate, because it spends the user's API credits.
struct AgentEvalView: View {
    /// The budget caps on offer, in USD. A fixed set keeps the control simple and readable at large text sizes.
    static let budgets = [10, 25, 50]
    static let defaultBudget = 25

    let env: EditorEnvironment

    @State private var eval: EvalRunner?
    @State private var recorder: EvalRecorder?
    @State private var model: AgentModel?
    @State private var repetitions = EvalRunner.repetitionRange.upperBound
    @State private var budget = Self.defaultBudget
    @State private var isConfirming = false
    @State private var saveError: String?
    @State private var isShowingSettings = false
    @State private var exportFile: ExportFile?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(env: EditorEnvironment) {
        self.env = env
        _model = State(initialValue: env.agentSettings.model)
    }

    private var prompts: [String] { env.agent.evalPrompts }
    private var totalRuns: Int { prompts.count * repetitions }
    private var isRunning: Bool { eval?.isRunning == true }

    var body: some View {
        List {
            // At accessibility sizes a pinned header would fill the screen, so it scrolls with the list instead.
            if let eval, typeSize.isAccessibilitySize {
                Section { EvalHeaderBar(eval: eval, model: model, isPinned: false) }
            }
            if let eval {
                if eval.state == .finished(.needsKey) { needsKeySection }
                if case .finished = eval.state { summarySections(eval) }
                resultsSections(eval)
            } else {
                introSections
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let eval, !typeSize.isAccessibilitySize { EvalHeaderBar(eval: eval, model: model, isPinned: true) }
        }
        .navigationTitle("Eval")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isRunning)
        // Pushed inside the Settings sheet: a swipe down mid-eval would drop the run with the view.
        .interactiveDismissDisabled(isRunning)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar { toolbar }
        .alert("Run the Eval?", isPresented: $isConfirming) {
            Button("Cancel", role: .cancel) {}
            Button("Run \(totalRuns) Apps") { start() }
        } message: {
            Text("""
            Builds \(totalRuns) apps (\(prompts.count) prompts × \(repetitions)) one after another on \(AgentModelBadge.name(model)), using your API key. Each app is run once to check it launches.

            Estimated cost: \(costText)
            The eval stops before a run once spending reaches $\(budget); the last run can overshoot that.
            """)
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsStack(settings: env.agentSettings)
        }
        .sheet(item: $exportFile) { file in
            ActivitySheet(items: [file.url]) { _, _, _ in }
                .presentationDetents([.medium, .large])
        }
        .onChange(of: isRunning) { _, running in UIApplication.shared.isIdleTimerDisabled = running }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task { runDemo() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if eval == nil {
            ToolbarItem(placement: .confirmationAction) {
                Button("Start") { isConfirming = true }.fontWeight(.semibold).disabled(EvalRunner.cantRunReason(model) != nil)
            }
        } else if let eval, eval.isRunning {
            ToolbarItem(placement: .cancellationAction) {
                Button(eval.isStopRequested ? "Stopping…" : "Stop") { eval.cancel() }
                    .disabled(eval.isStopRequested)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button("Export Results") { exportResults() }.fontWeight(.semibold)
            }
        }
    }

    // MARK: Before the run

    /// At accessibility sizes the label would hyphenate beside the stepper, so it goes above it.
    @ViewBuilder private var repetitionsStepper: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text("Repetitions: \(repetitions)")
                Stepper("Repetitions", value: $repetitions, in: EvalRunner.repetitionRange).labelsHidden()
            }
            .accessibilityElement(children: .combine)
        } else {
            Stepper("Repetitions: \(repetitions)", value: $repetitions, in: EvalRunner.repetitionRange)
        }
    }

    @ViewBuilder private var introSections: some View {
        Section {
            NavigationLink {
                ModelPickerView(settings: env.agentSettings, mode: .eval, selected: model) { model = $0 }
            } label: {
                LabeledContent("Model", value: AgentModelBadge.name(model))
            }
            if let model, let reason = EvalRunner.cantRunReason(model) {
                Label { Text("\(reason). Pick a priced model.") } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.footnote)
            }
            repetitionsStepper
            Picker("Budget", selection: $budget) {
                ForEach(Self.budgets, id: \.self) { Text("$\($0)").tag($0) }
            }
            LabeledContent("Apps to build", value: "\(totalRuns)")
            LabeledContent("Estimated cost", value: costText)
        } footer: {
            Text("Each run gets a fresh “Eval NN” project and builds like a chat, including running the app. It passes only if it builds and launches without a crash or hang. The eval stops before a run once spending reaches the budget, so the last run can overshoot it. \(EvalCostEstimate.assumption)")
        }
        Section("\(prompts.count) Prompts") {
            ForEach(Array(prompts.enumerated()), id: \.offset) { index, prompt in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    EvalIndex(index: index)
                    Text(prompt).font(.subheadline)
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: During and after

    private var needsKeySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("API Key Needed", systemImage: "key.fill")
                    .font(.headline).foregroundStyle(.orange)
                Text("\(model?.provider.displayName ?? "The provider") didn't accept the saved key, so the eval stopped instead of failing every prompt. Check it in Agent Settings, then run the eval again.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            Button { isShowingSettings = true } label: { Label("Agent Settings", systemImage: "key") }
        }
    }

    @ViewBuilder private func summarySections(_ eval: EvalRunner) -> some View {
        let s = eval.summary
        Section {
            EvalMetrics(rows: [
                [.init(Self.percent(s.passRate), "Pass rate"), .init(Self.percent(s.launchRate), "Launch rate"),
                 .init("\(s.crashCount)", "Crashes", isAlert: s.crashCount > 0)],
                [.init("\(s.compiledCount)/\(s.count)", "Compiled"), .init(Pricing.format(s.meanCostUSD), "Mean cost"),
                 .init(AgentFormat.duration(s.medianSeconds), "Median time")],
            ])
            .padding(.vertical, 6)
        } header: {
            Text("Summary")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if s.skippedCount > 0 {
                    Text("\(AgentFormat.count(s.skippedCount, "run")) \(s.skippedCount == 1 ? "was" : "were") skipped: spending reached the \(Pricing.format(eval.budgetUSD)) budget.")
                }
                if let saveError {
                    Text(saveError).foregroundStyle(.red)
                } else if let recorder {
                    Text("Saved to runs/\(recorder.folder.lastPathComponent)/eval.json. Export Results shares it with each run's screenshot.")
                }
            }
        }
        Section("Passes per Prompt") {
            ForEach(s.perPrompt, id: \.promptIndex) { tally in
                LabeledContent(AgentProjectName.derive(tally.prompt, existing: [])) {
                    Text("\(tally.passed)/\(tally.ran)").monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(EvalPresentation.tally(tally))
            }
        }
    }

    private static func percent(_ rate: Double) -> String { "\(Int((rate * 100).rounded()))%" }

    // MARK: Results

    @ViewBuilder private func resultsSections(_ eval: EvalRunner) -> some View {
        if eval.repetitions == 1 {
            Section("Results") {
                ForEach(Array(eval.prompts.enumerated()), id: \.offset) { index, prompt in
                    EvalResultRow(index: index, title: AgentProjectName.derive(prompt, existing: []),
                                  state: rowState(eval, prompt: index, repetition: 0))
                }
            }
        } else {
            ForEach(Array(eval.prompts.enumerated()), id: \.offset) { index, prompt in
                Section {
                    ForEach(0..<eval.repetitions, id: \.self) { rep in
                        EvalResultRow(index: nil, title: "Run \(rep + 1)", state: rowState(eval, prompt: index, repetition: rep))
                    }
                } header: {
                    HStack(spacing: 8) {
                        EvalIndex(index: index)
                        Text(AgentProjectName.derive(prompt, existing: []))
                    }
                    .textCase(nil)
                }
            }
        }
    }

    private func rowState(_ eval: EvalRunner, prompt: Int, repetition: Int) -> EvalResultRow.RowState {
        if let result = eval.results.first(where: { $0.promptIndex == prompt && $0.repetition == repetition }) {
            return result.skipped ? .skipped : .done(result)
        }
        if case .running(let p, let r) = eval.state, p == prompt, r == repetition {
            return .running(eval.current.map(Self.liveStatus) ?? "Starting")
        }
        if case .finished = eval.state { return .skipped }
        return .waiting
    }

    private static func liveStatus(_ runner: AgentRunner) -> String {
        let status = AgentRunHeader.status(runner.phase) ?? "Finishing"
        return runner.turns > 0 ? "Turn \(runner.turns) · \(status)" : status
    }

    private var costText: String { model.map { EvalCostEstimate.text(model: $0, apps: totalRuns) } ?? "unknown" }

    // MARK: Actions

    private func start() {
        guard eval == nil else { return }
        // The key can disappear between opening this screen and Start (deleted, or the Keychain locked).
        guard let picked = model, let key = env.agentSettings.loadKey(for: picked.provider) else {
            isShowingSettings = true; return
        }
        let kit = env.agent
        let builder = kit.makeBuilder()
        let recorder = EvalRecorder(runsRoot: kit.runsRoot, model: picked.id, provider: picked.provider, promptCount: prompts.count,
                                    repetitions: repetitions, budgetUSD: Double(budget))
        let runner = EvalRunner(prompts: prompts, store: env.store, model: picked, repetitions: repetitions,
                                budgetUSD: Double(budget),
                                makeBackend: { kit.makeEvalBackend(key, picked, $0) }, builder: builder,
                                isKnownSymbol: kit.isKnownSymbol, reference: kit.reference,
                                makeRunApp: kit.makeEvalAppRunner,
                                prepareRun: { _, project in
                                    // Each run is its own request: a build left from the last project must not be run.
                                    (builder as? any AgentLaunchBuilding)?.beginRequest()
                                    return recorder.prepareRun(project)
                                },
                                onRunFinished: { _, project, record in
                                    var folder: String?
                                    save { folder = try recorder.recordRun(record, project: project) }
                                    return folder
                                })
        self.recorder = recorder
        eval = runner
        save { try recorder.writeEval(results: [], status: .running) }
        Task {
            await runner.run()
            save { try recorder.writeEval(results: runner.results, status: Self.status(of: runner.state)) }
            if case .eval(_, _, true, _)? = env.scenario?.agentDemo { exportResults() }
        }
        // Keep eval.json current after every run, so a crash still leaves the results so far.
        observeResults(runner, recorder)
    }

    private func observeResults(_ runner: EvalRunner, _ recorder: EvalRecorder) {
        withObservationTracking { _ = runner.results.count } onChange: {
            Task { @MainActor in
                guard runner.isRunning else { return }
                save { try recorder.writeEval(results: runner.results, status: .running) }
                observeResults(runner, recorder)
            }
        }
    }

    private static func status(of state: EvalRunner.State) -> EvalRecord.Status {
        switch state {
        case .finished(.completed): .completed
        case .finished(.cancelled): .cancelled
        case .finished(.needsKey): .needsKey
        case .finished(.stoppedByBudget): .stoppedByBudget
        case .idle, .running: .running
        }
    }

    private func exportResults() {
        guard let eval, let recorder, !eval.isRunning else { return }
        do {
            let url = try recorder.export(results: eval.results, status: Self.status(of: eval.state))
            exportFile = ExportFile(url: url)
        } catch {
            saveError = "Couldn't export the eval: \(error.localizedDescription)"
        }
    }

    private func save(_ write: () throws -> Void) {
        do { try write() } catch { saveError = "Couldn't save the eval: \(error.localizedDescription)" }
    }

    private func runDemo() {
        guard case .eval(let autostart, let demoBudget, _, let confirms)? = env.scenario?.agentDemo, eval == nil else { return }
        if let demoBudget, Self.budgets.contains(demoBudget) { budget = demoBudget }
        if autostart { start() } else if confirms { isConfirming = true }
    }
}

private struct ExportFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Metric rows that sit in a grid, or stack one per line at accessibility text sizes where a grid column is too narrow.
private struct EvalMetrics: View {
    struct Item {
        let value: String
        let caption: String
        var isAlert = false
        init(_ value: String, _ caption: String, isAlert: Bool = false) {
            self.value = value; self.caption = caption; self.isAlert = isAlert
        }
    }

    let rows: [[Item]]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(rows.joined().enumerated()), id: \.offset) { _, item in metric(item) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, item in metric(item) } }
                }
            }
        }
    }

    private func metric(_ item: Item) -> some View { AgentMetric(value: item.value, caption: item.caption, isAlert: item.isAlert) }
}

/// Progress through the runs and the running totals: pinned under the navigation bar, or a plain list row.
private struct EvalHeaderBar: View {
    /// The spend, as a fraction of the budget, from which it shows orange.
    static let spendWarning = 0.8

    let eval: EvalRunner
    let model: AgentModel?
    let isPinned: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let done = eval.results.filter { !$0.skipped }.count
        let passed = eval.results.filter(\.passed).count
        let spent = eval.spentUSD
        let unpriced = eval.results.contains { !$0.skipped && $0.costUSD == nil }
        VStack(alignment: .leading, spacing: 10) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { statusRow }
            } else {
                HStack(spacing: 8) { statusRow }
            }
            ProgressView(value: Double(eval.results.count), total: Double(max(eval.totalRuns, 1)))
                .tint(passed == done ? .green : .orange)
            EvalMetrics(rows: [[
                .init("\(passed)/\(done)", "Passed", isAlert: passed < done),
                .init(unpriced ? "—" : Pricing.format(spent), "of \(Pricing.format(eval.budgetUSD)) budget",
                      isAlert: spent >= eval.budgetUSD * Self.spendWarning),
                .init(AgentFormat.duration(eval.results.map(\.seconds).reduce(0, +)), "Time"),
            ]])
        }
        .padding(.horizontal, isPinned ? 20 : 0)
        .padding(.vertical, isPinned ? 12 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if isPinned { Rectangle().fill(.bar) } }
        .overlay(alignment: .bottom) { if isPinned { Divider() } }
    }

    @ViewBuilder private var statusRow: some View {
        status
        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
        AgentModelBadge(model: model)
    }

    @ViewBuilder private var status: some View {
        switch eval.state {
        case .idle, .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(progressText).font(.subheadline.weight(.semibold))
            }
        case .finished(.completed):
            Label { Text("Eval Complete") } icon: { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green) }
                .font(.subheadline.weight(.semibold))
        case .finished(.cancelled):
            Label("Stopped after \(eval.results.count) of \(eval.totalRuns)", systemImage: "stop.circle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        case .finished(.stoppedByBudget):
            Label("Stopped at Budget", systemImage: "dollarsign.circle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
        case .finished(.needsKey):
            Label("API Key Needed", systemImage: "key.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
        }
    }

    /// "Prompt 4 of 10 · Rep 2 of 3" (no rep part for a single repetition).
    private var progressText: String {
        let prompt: Int, rep: Int
        if case .running(let p, let r) = eval.state { (prompt, rep) = (p, r) } else { (prompt, rep) = (0, 0) }
        let base = eval.repetitions > 1
            ? "Prompt \(prompt + 1) of \(eval.prompts.count) · Rep \(rep + 1) of \(eval.repetitions)"
            : "Prompt \(prompt + 1) of \(eval.prompts.count)"
        return eval.isStopRequested ? "Stopping after this run" : base
    }
}

private struct EvalIndex: View {
    let index: Int

    var body: some View {
        Text(String(format: "%02d", index + 1))
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(minWidth: 24, alignment: .leading)
    }
}

private struct EvalResultRow: View {
    enum RowState {
        case waiting, skipped
        case running(String)
        case done(EvalResult)
    }

    /// The prompt's number, or nil under a prompt's own section header.
    let index: Int?
    let title: String
    let state: RowState

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let index { EvalIndex(index: index) }
            VStack(alignment: .leading, spacing: 3) {
                Text(LocalizedStringKey(title))
                    .font(.body.weight(.medium))
                    .foregroundStyle(isPending ? .secondary : .primary)
                    .lineLimit(1)
                subtitle
            }
            Spacer(minLength: 8)
            icon
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var isPending: Bool {
        switch state {
        case .waiting, .skipped: true
        default: false
        }
    }

    @ViewBuilder private var subtitle: some View {
        switch state {
        case .waiting: Text("Waiting").font(.footnote).foregroundStyle(.tertiary)
        case .skipped: Text("Not run").font(.footnote).foregroundStyle(.tertiary)
        case .running(let status): Text(status).font(.footnote).foregroundStyle(.secondary)
        case .done(let result):
            LaunchBadge(result: result)
            Text(EvalPresentation.detail(result)).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .waiting, .skipped: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .done(let result): ResultIcon(succeeded: result.passed).imageScale(.large)
        }
    }
}

/// How the run's app did: Launched, Crashed, Hung, Didn't launch, or (when it never built) Didn't build.
private struct LaunchBadge: View {
    let result: EvalResult

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol).imageScale(.small)
            Text(text)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(tint)
    }

    private var text: String { result.compiled ? result.launch.label : "Didn't build" }

    private var symbol: String {
        guard result.compiled else { return "hammer.fill" }
        return switch result.launch {
        case .running: "checkmark.circle"
        case .crashed: "exclamationmark.octagon.fill"
        case .hung: "hourglass"
        case .launchFailed: "xmark.circle"
        case .unavailable: "questionmark.circle"
        }
    }

    private var tint: Color {
        guard result.compiled else { return .red }
        return switch result.launch {
        case .running: .green
        case .crashed, .launchFailed: .red
        case .hung: .orange
        case .unavailable: .secondary
        }
    }
}
