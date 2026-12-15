import EditRunKit
import Foundation
import SwiftUI

/// UI presentation of the pipeline's `BuildPhase` (defined with the build pipeline).
extension BuildPhase: Identifiable {
    var id: String { rawValue }

    var title: String {
        switch self {
        case .frontend: "Compiling"
        case .link: "Linking"
        case .package: "Packaging"
        case .launch: "Launching"
        }
    }

    var shortTitle: String {
        switch self {
        case .frontend: "Frontend"
        case .link: "Link"
        case .package: "Package"
        case .launch: "Launch"
        }
    }

    /// Position in the pipeline, 1-based, for "step n of 4" progress.
    var step: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }
}

/// Wall-clock milliseconds per phase. A phase that never ran is nil.
struct PhaseTimings: Equatable, Sendable {
    var frontend: Int?
    var link: Int?
    var package: Int?
    var launch: Int?

    subscript(phase: BuildPhase) -> Int? {
        switch phase {
        case .frontend: frontend
        case .link: link
        case .package: package
        case .launch: launch
        }
    }

    var total: Int { BuildPhase.allCases.compactMap { self[$0] }.reduce(0, +) }
}

/// Everything the UI needs from one finished build.
struct BuildReport: Equatable, Sendable {
    var succeeded: Bool
    /// Parsed compiler output; `Diagnostic.file` is the project-relative file name (or nil).
    var diagnostics: [Diagnostic]
    var timings: PhaseTimings
    /// `phys_footprint` before and after the build, if measured.
    var footprintBefore: UInt64?
    var footprintAfter: UInt64?
    /// A failure with no compiler diagnostic (link error, packaging error, host busy…).
    var failureMessage: String?
    /// False when the builder refused the call (busy, restart needed): nothing ran, so nothing is recorded.
    var didRun = true
    /// Set when the project's iOS SDK isn't installed: the version to offer a download of. Nothing ran.
    var missingSDKVersion: String?

    var errorCount: Int { diagnostics.filter { $0.severity == .error }.count }
    var warningCount: Int { diagnostics.filter { $0.severity == .warning }.count }

    var footprintDelta: Int64? {
        guard let footprintBefore, let footprintAfter else { return nil }
        return Int64(footprintAfter) - Int64(footprintBefore)
    }

    /// One-line summary persisted as `LastBuild.summary`.
    var summary: String {
        if succeeded {
            return warningCount == 0 ? "Succeeded" : "Succeeded · \(Self.count(warningCount, "warning"))"
        }
        // A message wins over a count: "WordKit failed to compile (not your code)" says more than "3 errors".
        if let failureMessage { return failureMessage }
        return errorCount > 0 ? Self.count(errorCount, "error") : "Failed"
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

/// The build pipeline as the editor UI sees it. `ProjectBuildModel` (the real pipeline) conforms
/// directly (`ProjectBuildModel+Building.swift`); `StubProjectBuilder` serves `-ui-demo` and previews.
///
/// Contract:
/// - Before snapshotting, the builder awaits `flushPendingEdits` (the screen sets it to save any
///   debounced autosave), so a build never reads stale files.
/// - It reports each phase as it starts via `onPhase` and returns when the build is done and the launch has
///   settled (first scene shown, or failed); watch `launchStatus` for what happens to the guest afterwards.
/// - It persists the project's `LastBuild`; the UI counts builds and keeps the session log.
/// - Status the UI renders (`canBuild`, `needsRestart`, `notice`, `launchStatus`) is observable.
@MainActor
protocol ProjectBuilding: AnyObject {
    /// False while a build runs and once lld can't run again in this process.
    var canBuild: Bool { get }
    var needsRestart: Bool { get }
    /// One-line message for a refused or non-compile problem ("Restart the app…", "compiler is busy…").
    var notice: String? { get }
    /// Where the launch of the latest build stands.
    var launchStatus: LaunchStatus { get }
    /// Why the latest launch's app crashed, read from its capture files; nil when it didn't or nothing was captured.
    var launchCrash: GuestCrashReport? { get }
    var flushPendingEdits: (@MainActor () async -> Void)? { get set }
    /// "Compiling <Package> (i of n)" while a package compiles; nil otherwise.
    var packageProgress: PackageBuildProgress? { get }

    func build(_ project: Project, onPhase: @escaping @MainActor (BuildPhase) -> Void) async -> BuildReport
}
