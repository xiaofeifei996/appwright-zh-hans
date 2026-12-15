import Foundation

/// Fixed for the life of one agent Live Activity.
public struct AgentActivityAttributes: Codable, Hashable, Sendable {
    public let projectID: String
    public let projectName: String
    public let symbol: String
    public let tintHex: String

    public init(projectID: String, projectName: String, symbol: String, tintHex: String) {
        self.projectID = projectID; self.projectName = projectName; self.symbol = symbol; self.tintHex = tintHex
    }
}

public struct BuildBadge: Codable, Hashable, Sendable {
    public let succeeded: Bool
    public let seconds: Int
    public init(succeeded: Bool, seconds: Int) { self.succeeded = succeeded; self.seconds = seconds }
}

/// What the Live Activity shows; changes over the request.
public struct AgentActivityState: Codable, Hashable, Sendable {
    public enum Phase: String, Codable, Hashable, Sendable {
        case thinking, editing, building, asking, readyToTest, done, failed, stopped

        public var label: String {
            switch self {
            case .thinking: "Thinking"
            case .editing: "Editing"
            case .building: "Building"
            case .asking: "Needs your answer"
            case .readyToTest: "Ready to test"
            case .done: "Done"
            case .failed: "Failed"
            case .stopped: "Stopped"
            }
        }

        public var symbol: String {
            switch self {
            case .thinking: "brain"
            case .editing: "pencil"
            case .building: "hammer.fill"
            case .asking: "questionmark.bubble.fill"
            case .readyToTest: "play.circle.fill"
            case .done: "checkmark.circle.fill"
            case .failed: "exclamationmark.triangle.fill"
            case .stopped: "stop.circle.fill"
            }
        }
    }

    public let phase: Phase
    public let turnsUsed: Int
    public let turnCap: Int
    public let lastBuild: BuildBadge?
    public let line: String

    public init(phase: Phase, turnsUsed: Int, turnCap: Int, lastBuild: BuildBadge? = nil, line: String) {
        self.phase = phase; self.turnsUsed = turnsUsed; self.turnCap = turnCap
        self.lastBuild = lastBuild; self.line = line
    }
}
