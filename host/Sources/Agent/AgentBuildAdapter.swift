import EditRunKit
import Foundation

/// A builder that can launch the one build a chat request made, not whatever built last app-wide.
@MainActor
protocol AgentLaunchBuilding: AgentBuilding {
    /// Forgets builds from earlier requests; call at the start of a request.
    func beginRequest()
    /// Launches this request's last successful build. False when there was none, it was already
    /// launched, or the launch was refused (another build is running).
    func launchRequestBuild() async -> Bool
}

/// What the agent's app check needs from the build side: this request's build, a watched launch of it, and a way to
/// say the check left the app open.
@MainActor
protocol AgentAppLaunching: AnyObject {
    /// This request's last successful build, without consuming it; nil if there is none.
    func peekRequestBuild() -> BuildOutcome?
    /// `shotAtMs` asks the guest to capture its screen that many ms after it starts; nil for no capture.
    /// `agentCheck` tells the guest it is an agent check (see `GuestAgentCheck`).
    func launchForCheck(_ build: BuildOutcome, runDirectory: URL, shotAtMs: Int?, agentCheck: GuestAgentCheck) async -> GuestLaunchRecord?
    /// The check left the app running: the build counts as launched.
    func markLaunched(_ build: BuildOutcome)
}

/// Lets the agent compile through the app's real build pipeline. Agent builds never launch by themselves: only
/// the final successful one does, after the run ends.
@MainActor
final class AgentBuildAdapter: AgentBuilding, AgentLaunchBuilding, AgentAppLaunching {
    private let model: ProjectBuildModel
    /// The latest build of the current request, if it succeeded. Launching uses this exact build, so another
    /// project's Build & Run in between can't swap or invalidate the artifact.
    private var requestBuild: BuildOutcome?
    /// Called when each build phase starts: the background task's progress moves with it.
    var onPhase: (@MainActor () -> Void)?

    init(model: ProjectBuildModel) { self.model = model }

    func build(projectID: UUID) async -> AgentBuildResult { await buildReport(projectID: projectID).result }

    func buildReport(projectID: UUID) async -> AgentBuildReport {
        guard let outcome = await model.build(projectID: projectID, launch: false, onPhase: { [weak self] _ in self?.onPhase?() }) else {
            requestBuild = nil
            return AgentBuildReport(result: AgentBuildMapping.result(kind: .refused, diagnostics: [], message: model.notice))
        }
        requestBuild = outcome.succeeded ? outcome : nil
        return AgentBuildReport(result: AgentBuildMapping.result(kind: Self.kind(of: outcome.status), diagnostics: outcome.diagnostics,
                                                                 message: outcome.message),
                                compiled: outcome.compiledPackages ?? [])
    }

    func beginRequest() { requestBuild = nil }

    func peekRequestBuild() -> BuildOutcome? { requestBuild }

    func launchForCheck(_ build: BuildOutcome, runDirectory: URL, shotAtMs: Int?, agentCheck: GuestAgentCheck) async -> GuestLaunchRecord? {
        await model.launchForCheck(build: build, runDirectory: runDirectory, shotAtMs: shotAtMs, agentCheck: agentCheck)
    }

    func markLaunched(_ build: BuildOutcome) {
        model.markLaunched(build: build)
        if requestBuild?.buildNumber == build.buildNumber { requestBuild = nil }
    }

    func launchRequestBuild() async -> Bool {
        guard let outcome = requestBuild else { return false }
        requestBuild = nil
        return await model.launch(build: outcome)
    }

    /// Launches the last successful build (the Build & Run path).
    func launchFinalBuild() async { await model.launchLastBuild() }

    private static func kind(of status: BuildStatus) -> AgentBuildMapping.Kind {
        switch status {
        case .succeeded: .succeeded
        case .compileFailed: .compileFailed
        case .linkFailed: .linkFailed
        case .packageFailed: .packageFailed
        case .dependencyFailed: .dependencyFailed
        case .needsRestart: .needsRestart
        case .busy: .busy
        case .setupFailed, .sdkMissing: .setupFailed
        }
    }
}
