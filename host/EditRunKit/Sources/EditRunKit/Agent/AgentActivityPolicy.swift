import AgentActivityModel

/// Which phases show our Live Activity. The system also shows one for the continued-processing task; this is the
/// single switch point if we later keep ours only for asking, readyToTest and terminal phases.
public enum AgentActivityPolicy {
    public static func showsOurActivity(for phase: AgentActivityState.Phase) -> Bool { true }
}
