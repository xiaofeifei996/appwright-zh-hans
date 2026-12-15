import ActivityKit
import AgentActivityModel

extension AgentActivityAttributes: @retroactive ActivityAttributes {
    public typealias ContentState = AgentActivityState
}
