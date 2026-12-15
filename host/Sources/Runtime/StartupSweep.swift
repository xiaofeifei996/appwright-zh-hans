import EditRunKit
import Foundation
import os

/// The one-time orphan sweep (deletes installed project apps whose project is gone, left by deletions made before
/// project delete cleaned up its install). Runs at startup, behind a flag that is only set once a sweep finished
/// without failures, and records its counts in `runs/<stamp>-orphan-sweep/result.json` so Share All Runs carries them.
enum StartupSweep {
    static let flagKey = "appsHome.orphanSweep.v1"
    /// The sweep runs at most once per process, even when it fails and leaves the flag unset: the Apps tab and the
    /// root view can re-run their `.task` when they reappear, and a retry belongs to the next launch.
    private static let hasRunInThisProcess = OSAllocatedUnfairLock(initialState: false)
    private static let log = Logger(subsystem: "studio.blackpaw.appwright", category: "orphan-sweep")

    @discardableResult
    static func runOnce(store: ProjectStore, installRoot: URL, documents: URL,
                        defaults: UserDefaults = .standard, now: Date = Date()) -> SweepReport? {
        guard !defaults.bool(forKey: flagKey) else { return nil }
        guard !hasRunInThisProcess.withLock({ ran in defer { ran = true }; return ran }) else { return nil }
        let report = OrphanSweep.run(installer: GuestInstaller(root: installRoot), listing: store.list())
        guard report.didRun else {
            log.notice("orphan sweep skipped: the project list was incomplete")
            return report
        }
        record(report, documents: documents, now: now)
        if report.failedBundleIDs.isEmpty { defaults.set(true, forKey: flagKey) }
        log.notice("orphan sweep removed \(report.removedBundleIDs.count) apps, \(report.removedContainers) containers, \(report.failedBundleIDs.count) failed")
        return report
    }

    private static func record(_ report: SweepReport, documents: URL, now: Date) {
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "")
        let dir = documents.appendingPathComponent("runs/\(stamp)-orphan-sweep", isDirectory: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try encoder.encode(["orphanSweep": report]).write(to: dir.appendingPathComponent("result.json"), options: .atomic)
        } catch {
            log.error("couldn't write the orphan sweep record: \(error.localizedDescription)")
        }
    }
}
