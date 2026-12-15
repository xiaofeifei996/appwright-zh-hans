#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// What the simulator scenarios use to watch launches: every record the launcher writes comes through its sink
/// (so counts never depend on log text). With `presents`, a stand-in presenter loads the guest's controller view,
/// but only while the launcher says it is showing the guest; scenarios that mount the editor leave it off and
/// rely on the real `guestPresentation` cover.
///
/// The stub guest starts when its controller's view loads (as the device's does), so a launcher that never
/// presents leaves the guest unstarted, the launch times out and `launchCount` stays short: the scenarios fail.
@MainActor
final class LaunchProbe {
    private(set) var records: [GuestLaunchRecord] = []
    private let launcher: GuestLauncher
    private var presenter: Task<Void, Never>?

    /// Launches that showed a first scene. A later stop or crash adds a record with another outcome, not a second launch.
    var launchCount: Int { records.filter { $0.outcome == .launched }.count }
    /// The runtime that ran the last launch ("stub" on the simulator).
    var runtimeName: String? { records.last?.runtime.rawValue }

    static let presentInterval: Duration = .milliseconds(20)

    init(launcher: GuestLauncher, presents: Bool = true) {
        self.launcher = launcher
        launcher.recordSink = { [weak self] in self?.records.append($0) }
        guard presents else { return }
        presenter = Task { [weak self] in
            while !Task.isCancelled {
                self?.presentIfShowing()
                try? await Task.sleep(for: Self.presentInterval)
            }
        }
    }

    deinit { presenter?.cancel() }

    private func presentIfShowing() {
        guard launcher.isShowingGuest, let controller = launcher.guestController, !controller.isViewLoaded else { return }
        controller.loadViewIfNeeded()
    }

    /// `launch.outcome` in the run's result.json, as written when the launch settled.
    static func launchOutcome(runDirectory: String?) -> String? {
        guard let runDirectory,
              let data = try? Data(contentsOf: URL(fileURLWithPath: runDirectory).appendingPathComponent("result.json")),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let launch = object["launch"] as? [String: Any] else { return nil }
        return launch["outcome"] as? String
    }
}
#endif
