import Foundation

/// The root tabs: launch-only Apps grid and the Projects list used for editing.
public enum RootTab: String, Sendable, Hashable {
    case apps, projects

    /// Apps normally. A scripted scenario (e2e, demo) drives the Projects tab's navigation stack, so it opens there
    /// unless it names a tab. Without a scenario a tab request means nothing.
    public static func initial(scenarioIsActive: Bool, scenarioTab: RootTab?) -> RootTab {
        guard scenarioIsActive else { return .apps }
        return scenarioTab ?? .projects
    }
}
