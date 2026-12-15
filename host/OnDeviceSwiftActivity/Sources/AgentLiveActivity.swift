import ActivityKit
import AgentActivityModel
import SwiftUI
import WidgetKit

/// The agent's Live Activity. The views live in `ActivityUI/`, shared with the app's gallery scene.
struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            AgentLockScreenView(attributes: context.attributes, state: context.state)
                .padding(16)
                .widgetURL(Self.url(context.attributes))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { AgentExpandedLeading(attributes: context.attributes) }
                DynamicIslandExpandedRegion(.trailing) {
                    AgentExpandedTrailing(attributes: context.attributes, state: context.state)
                }
                DynamicIslandExpandedRegion(.center) {
                    AgentExpandedCenter(attributes: context.attributes, state: context.state)
                }
                DynamicIslandExpandedRegion(.bottom) { AgentExpandedBottom(state: context.state) }
            } compactLeading: {
                AgentCompactLeading(attributes: context.attributes)
            } compactTrailing: {
                AgentCompactTrailing(attributes: context.attributes, state: context.state)
            } minimal: {
                AgentMinimalView(attributes: context.attributes)
            }
            .widgetURL(Self.url(context.attributes))
        }
    }

    private static func url(_ attributes: AgentActivityAttributes) -> URL? {
        URL(string: "appwright://agent/\(attributes.projectID)")
    }
}
