import EditRunKit
import Foundation

/// The real pipeline behind the editor UI: `ProjectBuildModel` is the `ProjectBuilding`.
extension ProjectBuildModel: ProjectBuilding {
    func build(_ project: Project, onPhase: @escaping @MainActor (BuildPhase) -> Void) async -> BuildReport {
        guard let outcome = await build(projectID: project.id, onPhase: onPhase) else {
            return Self.refusedReport(notice ?? "A build can't start right now.")
        }
        return Self.report(from: outcome)
    }

    static func report(from outcome: BuildOutcome) -> BuildReport {
        var timings = PhaseTimings()
        for timing in outcome.phases {
            let ms = Int(timing.milliseconds.rounded())
            switch timing.phase {
            case .frontend: timings.frontend = ms
            case .link: timings.link = ms
            case .package: timings.package = ms
            case .launch: timings.launch = ms
            }
        }
        let measured = outcome.footprintBeforeBytes > 0 && outcome.footprintAfterBytes > 0
        return BuildReport(succeeded: outcome.succeeded, diagnostics: outcome.diagnostics, timings: timings,
                           footprintBefore: measured ? outcome.footprintBeforeBytes : nil,
                           footprintAfter: measured ? outcome.footprintAfterBytes : nil,
                           failureMessage: outcome.message,
                           didRun: outcome.status != .busy && outcome.status != .sdkMissing
                               && !(outcome.status == .needsRestart && outcome.runIndexInProcess == 0),
                           missingSDKVersion: outcome.status == .sdkMissing ? outcome.missingSDKVersion : nil)
    }

    static func refusedReport(_ message: String) -> BuildReport {
        BuildReport(succeeded: false, diagnostics: [], timings: PhaseTimings(), failureMessage: message, didRun: false)
    }
}
