import EditRunKit
import Foundation
import Observation
import SwiftUI

/// Stand-in for the real pipeline, used only by `-ui-demo` and previews. Walks the phases with short
/// delays, fakes timings and footprint, and derives canned diagnostics from the sources so the
/// UI's error and success states can be exercised:
/// - `let x: Int = "…"` → error "cannot convert value of type 'String' to specified type 'Int'"
/// - `let unused… = …` → warning "initialization of immutable value … was never used"
@MainActor @Observable
final class StubProjectBuilder: ProjectBuilding {
    private let store: ProjectStore
    private let phaseDelay: Duration
    private(set) var launchStatus = LaunchStatus.none
    private(set) var launchCrash: GuestCrashReport?
    /// Screenshot scenes: the app "crashes" after launching with this report.
    var scriptedCrash: GuestCrashReport?
    var flushPendingEdits: (@MainActor () async -> Void)?
    let canBuild = true
    let needsRestart = false
    let notice: String? = nil
    let packageProgress: PackageBuildProgress? = nil

    init(store: ProjectStore, phaseDelay: Duration = .milliseconds(350)) {
        self.store = store
        self.phaseDelay = phaseDelay
    }

    func build(_ project: Project, onPhase: @escaping @MainActor (BuildPhase) -> Void) async -> BuildReport {
        launchStatus = .none
        launchCrash = nil
        await flushPendingEdits?()
        let sources = project.fileOrder.map { name in (name, (try? store.read(file: name, in: project.id)) ?? "") }
        let diagnostics = sources.flatMap { Self.cannedDiagnostics(file: $0.0, text: $0.1) }
        let failed = diagnostics.contains { $0.severity == .error }
        let base: UInt64 = 142 << 20

        onPhase(.frontend)
        try? await Task.sleep(for: phaseDelay)
        if failed {
            let report = BuildReport(succeeded: false, diagnostics: diagnostics, timings: PhaseTimings(frontend: 214),
                                     footprintBefore: base, footprintAfter: base + (3 << 20))
            persist(report, for: project)
            return report
        }
        for phase in BuildPhase.allCases.dropFirst() {
            onPhase(phase)
            try? await Task.sleep(for: phaseDelay)
        }
        if let crash = scriptedCrash {
            launchStatus = .exited(.crashed, detail: crash.summary.reasonLine, ranForMs: 4_200)
            launchCrash = crash
        } else {
            launchStatus = .running
        }
        let report = BuildReport(succeeded: true, diagnostics: diagnostics,
                                 timings: PhaseTimings(frontend: 231, link: 108, package: 41, launch: 12),
                                 footprintBefore: base, footprintAfter: base + (5 << 20))
        persist(report, for: project)
        return report
    }

    func scenePhaseChanged(_ phase: ScenePhase) {}

    private func persist(_ report: BuildReport, for project: Project) {
        try? store.saveLastBuild(LastBuild(succeeded: report.succeeded, finishedAt: Date(), summary: report.summary), for: project.id)
    }

    static func cannedDiagnostics(file: String, text: String) -> [Diagnostic] {
        text.components(separatedBy: "\n").enumerated().compactMap { index, line in
            if let match = line.range(of: #": Int = ""#), let quote = line[match].firstIndex(of: "\"") {
                return Diagnostic(file: file, line: index + 1, column: column(of: quote, in: line), severity: .error,
                                  message: "cannot convert value of type 'String' to specified type 'Int'")
            }
            if let match = line.range(of: #"let unused\w*"#, options: .regularExpression) {
                let name = line[match].dropFirst(4)
                return Diagnostic(file: file, line: index + 1, column: column(of: match.lowerBound, in: line), severity: .warning,
                                  message: "initialization of immutable value '\(name)' was never used; consider replacing with assignment to '_' or removing it")
            }
            return nil
        }
    }

    /// 1-based UTF-8 column, matching the compiler's convention.
    private static func column(of index: String.Index, in line: String) -> Int {
        line.utf8.distance(from: line.startIndex, to: index) + 1
    }
}
