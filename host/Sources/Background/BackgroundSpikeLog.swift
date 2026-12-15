import EditRunKit
import Foundation
import UIKit

/// Appends one JSON line per event to `bgspike.jsonl` so a kill keeps what happened so far, and tracks whether
/// the app is foreground or background without touching UIKit off the main thread.
final class BackgroundSpikeLog: @unchecked Sendable {
    static let eventsFile = "bgspike.jsonl"
    static let summaryFile = "bgspike.json"

    let folder: URL
    private let lock = NSLock()
    private let start = Date()
    private var events: [BackgroundSpikeEvent] = []
    private var state: BackgroundSpikeEvent.AppState
    private let handle: FileHandle?
    private var observers: [NSObjectProtocol] = []

    @MainActor
    init(folder: URL) {
        self.folder = folder
        state = UIApplication.shared.applicationState == .background ? .background : .foreground
        let url = folder.appendingPathComponent(Self.eventsFile)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        let center = NotificationCenter.default
        let set: (BackgroundSpikeEvent.AppState) -> @Sendable (Notification) -> Void = { new in
            { [weak self] _ in self?.setState(new) }
        }
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil, using: set(.background)),
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil, using: set(.foreground)),
        ]
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        try? handle?.close()
    }

    var appState: BackgroundSpikeEvent.AppState { lock.lock(); defer { lock.unlock() }; return state }

    private func setState(_ new: BackgroundSpikeEvent.AppState) {
        lock.lock(); state = new; lock.unlock()
        record(.phase, detail: "app \(new.rawValue)")
    }

    func record(_ kind: BackgroundSpikeEvent.Kind, value: Double? = nil, detail: String? = nil) {
        let footprint = Memory.snapshot().map { Double($0.physFootprint) / 1_048_576 }
        lock.lock(); defer { lock.unlock() }
        let event = BackgroundSpikeEvent(t: Date().timeIntervalSince(start), kind: kind, app: state, value: value,
                                         footprintMB: footprint, detail: detail)
        events.append(event)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let line = try? encoder.encode(event) { try? handle?.write(contentsOf: line + Data("\n".utf8)) }
    }

    var snapshot: [BackgroundSpikeEvent] { lock.lock(); defer { lock.unlock() }; return events }

    func writeSummary() -> BackgroundSpikeSummary {
        let summary = BackgroundSpikeSummary.summarize(snapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(summary).write(to: folder.appendingPathComponent(Self.summaryFile))
        return summary
    }

    /// The newest run's summary, or the note that it ended without a `finish` event.
    static func lastRunDescription(runsRoot: URL) -> String? {
        let fm = FileManager.default
        let runs = ((try? fm.contentsOfDirectory(at: runsRoot, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix("-bgspike") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let last = runs.last,
              let data = try? Data(contentsOf: last.appendingPathComponent(eventsFile)) else { return nil }
        let events = data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDecoder().decode(BackgroundSpikeEvent.self, from: Data($0)) }
        let s = BackgroundSpikeSummary.summarize(events)
        if s.killed { return "Last run ended early (app killed?) after \(Int(events.last?.t ?? 0)) s; \(s.bgSurvivalSeconds.rounded()) s in background." }
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "–" }
        return "Last run: submitted \(s.submitted)\(s.refusedReason.map { " (refused: \($0))" } ?? ""), background \(Int(s.bgSurvivalSeconds)) s, "
            + "expired \(s.expiredAt.map { "\(Int($0)) s" } ?? "never"), builds fg \(f(s.fgBuildMedian)) s / bg \(f(s.bgBuildMedian)) s, "
            + "activity updates \(s.activityUpdates), peak \(Int(s.peakFootprintMB ?? 0)) MB."
    }
}
