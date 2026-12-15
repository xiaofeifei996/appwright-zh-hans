import Foundation
import Observation

/// Drives one import at a time, from a zip or a GitHub repo, through to a project: fetch, map, stage, ask on a bundle ID
/// collision, resolve packages and commit. Work folders live under the importer's staging root, so a crash leaves
/// nothing the next purge doesn't remove; a cancel or a failure removes them at once.
@MainActor @Observable
public final class ProjectImportModel {
    public typealias FetchGitHub = @Sendable (GitHubImportInput, URL) async throws -> GitHubRepoFetch
    public typealias ResolvePackages = @Sendable (StagedImport) async throws -> StagedImport

    public enum Phase: Equatable {
        case idle
        /// Reading the zip or downloading the repo.
        case fetching
        case mapping
        /// A local project has the imported bundle ID. `refusal` says why the last Replace was refused.
        case needsChoice(existing: Project, refusal: ReplaceRefusal?)
        /// Adding packages and writing the project.
        case committing
        /// `report` is nil when the import was clean.
        case finished(Project, report: ImportReport?)
        case failed(String)
    }

    /// Why a Replace was refused. Each refusal is a new value, so a second refusal is still a change to observe.
    public struct ReplaceRefusal: Equatable, Sendable {
        public let message: String
        let attempt: Int
    }

    public private(set) var phase: Phase = .idle

    @ObservationIgnored private let importer: ProjectImporter
    @ObservationIgnored private let fetchGitHub: FetchGitHub
    @ObservationIgnored private let resolvePackages: ResolvePackages
    @ObservationIgnored private let isAgentBusy: @MainActor (UUID) -> Bool
    @ObservationIgnored private let limits: ImportLimits
    @ObservationIgnored private let defaultSDKVersion: @Sendable () -> String
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var staged: StagedImport?
    @ObservationIgnored private var refusals = 0

    /// - Parameters:
    ///   - fetchGitHub: downloads a repo into the given work folder; the host builds it with the stored token.
    ///   - isAgentBusy: whether a project's agent has a request in flight. Replace is refused while it does.
    public init(importer: ProjectImporter, fetchGitHub: @escaping FetchGitHub, resolvePackages: @escaping ResolvePackages,
                isAgentBusy: @escaping @MainActor (UUID) -> Bool, limits: ImportLimits = .standard,
                defaultSDKVersion: @escaping @Sendable () -> String = { BuildSettings.legacySDKVersion }) {
        self.defaultSDKVersion = defaultSDKVersion
        self.importer = importer
        self.fetchGitHub = fetchGitHub
        self.resolvePackages = resolvePackages
        self.isAgentBusy = isAgentBusy
        self.limits = limits
    }

    public var isWorking: Bool {
        switch phase {
        case .fetching, .mapping, .committing: true
        default: false
        }
    }

    // MARK: Starting

    /// Imports the zip the file importer picked, under its security scope. A copy the picker made is deleted once read.
    public func importZip(_ result: Result<URL, Error>) {
        guard work == nil else {
            if case .success(let url) = result { PickedCopy.discard(url) }
            return
        }
        switch result {
        case .failure(let error):
            discardStaged()
            phase = .failed(error.localizedDescription)
        case .success(let url):
            let limits = limits, defaultSDKVersion = defaultSDKVersion()
            start { work in
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    PickedCopy.discard(url)
                }
                let root = work.appendingPathComponent("zip")
                try ProjectZipExtractor.extract(zip: url, to: root, limits: limits)
                return (root, ImportContext(fallbackName: url.deletingPathExtension().lastPathComponent, defaultSDKVersion: defaultSDKVersion))
            }
        }
    }

    /// Imports `owner/repo` or a github.com link.
    public func importGitHub(_ text: String) {
        guard work == nil else { return }
        let input: GitHubImportInput
        switch GitHubImportInput.parse(text) {
        case .failure(let error):
            discardStaged()
            phase = .failed(error.localizedDescription)
            return
        case .success(let parsed): input = parsed
        }
        let fetchGitHub = fetchGitHub, defaultSDKVersion = defaultSDKVersion()
        start { work in
            let fetched = try await fetchGitHub(input, work)
            let fallback = fetched.origin.subdir.map { ($0 as NSString).lastPathComponent } ?? input.repo
            return (fetched.root, ImportContext(fallbackName: fallback, origin: fetched.origin, defaultSDKVersion: defaultSDKVersion))
        }
    }

    // MARK: Choosing

    /// Replaces the colliding project, unless its agent is running.
    public func replace() {
        guard case .needsChoice(let existing, _) = phase, let staged, work == nil else { return }
        guard !isAgentBusy(existing.id) else { return refuseReplace(of: existing) }
        commit(staged, replacing: existing) { importer, staged in try importer.commitReplace(staged, into: existing.id).project }
    }

    public func importAsCopy() {
        guard case .needsChoice = phase, let staged, work == nil else { return }
        commit(staged) { importer, staged in try importer.commitCopy(staged) }
    }

    /// Stops the import in flight, or drops the one waiting for a choice. Nothing is left behind either way.
    public func cancel() {
        if let work {
            work.cancel()
            return
        }
        discardStaged()
        phase = .idle
    }

    /// Back to idle after a finish or a failure.
    public func dismiss() {
        guard work == nil else { return }
        discardStaged()
        phase = .idle
    }

    /// Waits for the work in flight, if any. For tests.
    func settle() async {
        // A finished fetch hands over to a commit task, so wait until no task is left.
        while let current = work {
            await current.value
            if work == current { break }
        }
    }

    private func refuseReplace(of existing: Project) {
        refusals += 1
        phase = .needsChoice(existing: existing,
                             refusal: ReplaceRefusal(message: Self.agentRunningRefusal(existing.name), attempt: refusals))
    }

    static func agentRunningRefusal(_ name: String) -> String {
        "The agent is working on “\(name)”. Stop the agent first, or import as a copy."
    }

    // MARK: Pipeline

    /// Fetches into a fresh work folder, maps and stages; then commits, or waits for a choice on a collision.
    private func start(_ fetch: @escaping @Sendable (URL) async throws -> (URL, ImportContext)) {
        // A new import replaces one still waiting for a choice.
        discardStaged()
        phase = .fetching
        let importer = importer
        let workDirectory = importer.stagingRoot.appendingPathComponent("work-\(UUID().uuidString)")
        work = Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: workDirectory) }
            do {
                try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
                let (root, context) = try await fetch(workDirectory)
                try Task.checkCancellation()
                self?.phase = .mapping
                let staged = try await Self.stage(root: root, context: context, importer: importer)
                guard let self, !Task.isCancelled else { importer.discard(staged); throw CancellationError() }
                if let existing = importer.store.project(withBundleID: staged.project.bundleID) {
                    self.staged = staged
                    self.phase = .needsChoice(existing: existing, refusal: nil)
                    self.work = nil
                    return
                }
                self.work = nil
                self.commit(staged) { importer, staged in
                    guard case .created(let project) = try importer.commitNew(staged) else {
                        throw ImportError.writeFailed("another project took the bundle ID")
                    }
                    return project
                }
            } catch {
                self?.work = nil
                self?.fail(error)
            }
        }
    }

    /// Resolves packages, then runs `write` off the main actor. A Replace checks the target's agent again just before
    /// writing, since a request may have started while packages resolved.
    private func commit(_ staged: StagedImport, replacing existing: Project? = nil,
                        _ write: @escaping @Sendable (ProjectImporter, StagedImport) throws -> Project) {
        phase = .committing
        self.staged = staged
        let importer = importer, resolvePackages = resolvePackages
        work = Task { [weak self] in
            do {
                let resolved = try await resolvePackages(staged)
                try Task.checkCancellation()
                if let existing, let self, self.isAgentBusy(existing.id) {
                    self.staged = resolved
                    self.work = nil
                    self.refuseReplace(of: existing)
                    return
                }
                let project = try await Self.run { try write(importer, resolved) }
                self?.staged = nil
                self?.work = nil
                self?.phase = .finished(project, report: resolved.report.isClean ? nil : resolved.report)
            } catch {
                self?.work = nil
                self?.fail(error)
            }
        }
    }

    private func fail(_ error: any Error) {
        discardStaged()
        phase = error is CancellationError ? .idle : .failed(error.localizedDescription)
    }

    private func discardStaged() {
        if let staged { importer.discard(staged) }
        staged = nil
    }

    private nonisolated static func stage(root: URL, context: ImportContext,
                                          importer: ProjectImporter) async throws -> StagedImport {
        try await run {
            let tree = try ImportTree.scan(directory: root)
            let mapping = try ImportMapper.map(tree, context: context).get()
            return try importer.stage(mapping, from: tree)
        }
    }

    /// Runs file work off the main actor.
    private nonisolated static func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try body() }.value
    }
}
