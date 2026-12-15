import EditRunKit
import Foundation

/// Files of one eval: each run's folder `runs/<ts>-agent-<module>-<id>/` (its `agent.json` and the app-run screenshots,
/// so "Share all runs" picks it up like any run), and `runs/<ts>-eval/eval.json`, rewritten after every run.
@MainActor
final class EvalRecorder {
    let folder: URL
    private let runsRoot: URL
    private let model: String
    private let provider: ModelProvider
    private let promptCount: Int
    let repetitions: Int
    let budgetUSD: Double
    private let clock: () -> Date
    /// Run folders made before their run, by project, so the app runner's screenshots and `agent.json` share one.
    private var prepared: [UUID: URL] = [:]

    init(runsRoot: URL, model: String, provider: ModelProvider = .anthropic, promptCount: Int, repetitions: Int, budgetUSD: Double,
         clock: @escaping () -> Date = Date.init) {
        self.runsRoot = runsRoot
        self.model = model
        self.provider = provider
        self.promptCount = promptCount
        self.repetitions = repetitions
        self.budgetUSD = budgetUSD
        self.clock = clock
        let stamp = ISO8601DateFormatter().string(from: clock()).replacingOccurrences(of: ":", with: "")
        folder = runsRoot.appendingPathComponent("\(stamp)-eval")
    }

    /// Makes the run's folder before it starts (the app runner writes screenshots into it) and returns it; nil if it
    /// can't be created, in which case the run goes on without screenshots.
    func prepareRun(_ project: Project) -> URL? {
        let unique = String(project.id.uuidString.prefix(6)).lowercased()
        let url = runsRoot.appendingPathComponent(
            AgentRunFiles.folderName(startedAt: clock(), projectName: project.name, unique: unique))
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch { return nil }
        prepared[project.id] = url
        return url
    }

    /// Writes the run's `agent.json` into its prepared folder and returns the folder's name.
    func recordRun(_ record: AgentRunRecord, project: Project) throws -> String {
        let url = prepared[project.id] ?? runsRoot.appendingPathComponent(
            AgentRunFiles.folderName(startedAt: clock(), projectName: project.name))
        try AgentRunRecorder(folder: url).write(record)
        return url.lastPathComponent
    }

    func writeEval(results: [EvalResult], status: EvalRecord.Status) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try record(results: results, status: status).encoded().write(to: folder.appendingPathComponent("eval.json"), options: .atomic)
    }

    private func record(results: [EvalResult], status: EvalRecord.Status) -> EvalRecord {
        EvalRecord(model: model, provider: provider, status: status, promptCount: promptCount, repetitions: repetitions,
                   budgetUSD: budgetUSD, results: results)
    }

    /// Zips `eval.json`, each run's `agent.json` and final screenshot into a temporary file to share.
    func export(results: [EvalResult], status: EvalRecord.Status,
                temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let fm = FileManager.default
        // The zip holds its source folder, so name it after the eval.
        let scratch = temporaryDirectory.appendingPathComponent("appwright-eval-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: scratch) }
        let staging = scratch.appendingPathComponent(folder.lastPathComponent)
        try EvalExport.stage(record: record(results: results, status: status), runsRoot: runsRoot, into: staging)
        return try RunsExporter.zip(staging, to: temporaryDirectory.appendingPathComponent("\(folder.lastPathComponent).zip"))
    }
}
