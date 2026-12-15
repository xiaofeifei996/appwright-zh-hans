import Foundation
import AgentActivityModel

/// Why a request is waiting for the user to come back and look at the app.
public enum AgentActivityPause: Equatable, Sendable { case run, finalCheck, network }

/// Maps runner state to what the Live Activity shows. Pure.
public enum AgentActivityMapping {
    /// ActivityKit caps the payload at 4 KB, so the line is bounded in bytes, not characters.
    public static let maxLineBytes = 60
    public static let waitingForConnectionLine = "Waiting for a connection…"

    public static func state(runnerPhase: AgentRunner.Phase, turns: Int, caps: AgentRunner.Caps,
                             lastBuild: BuildBadge?, pause: AgentActivityPause?,
                             log: [AgentLogEntry]) -> AgentActivityState {
        // A stall on the network isn't "ready to test", and the activity's phases are shared with the widget, so it
        // reads as thinking with its own line.
        if pause == .network || runnerPhase == .paused(.network) {
            return AgentActivityState(phase: .thinking, turnsUsed: turns, turnCap: caps.maxTurns, lastBuild: lastBuild,
                                      line: truncated(waitingForConnectionLine))
        }
        let phase = activityPhase(runnerPhase, pause: pause)
        // The badge describes the last finished build; while the next one runs it would read as the current result.
        return AgentActivityState(phase: phase, turnsUsed: turns, turnCap: caps.maxTurns,
                                  lastBuild: phase == .building ? nil : lastBuild,
                                  line: truncated(line(phase, runnerPhase: runnerPhase, log: log)))
    }

    /// The Live Activity runs in another process and can't resolve SwiftUI system colours, so each tint is sent as the
    /// iOS system colour's sRGB light-mode value.
    public static func tintHex(_ tint: AppTint) -> String {
        switch tint {
        case .red: "#FF3B30"
        case .orange: "#FF9500"
        case .yellow: "#FFCC00"
        case .green: "#34C759"
        case .mint: "#00C7BE"
        case .teal: "#30B0C7"
        case .cyan: "#32ADE6"
        case .blue: "#007AFF"
        case .indigo: "#5856D6"
        case .purple: "#AF52DE"
        case .pink: "#FF2D55"
        case .brown: "#A2845E"
        }
    }

    static func activityPhase(_ phase: AgentRunner.Phase, pause: AgentActivityPause?) -> AgentActivityState.Phase {
        switch phase {
        case .finished(.succeeded), .finished(.answered): return .done
        case .finished(.cancelled): return .stopped
        case .finished: return .failed
        default: break
        }
        if pause != nil { return .readyToTest }
        switch phase {
        case .paused: return .readyToTest
        case .idle, .thinking, .runningApp: return .thinking
        case .tool(let name): return ["write_file", AgentTools.editFileName, "delete_file"].contains(name) ? .editing : .thinking
        case .building: return .building
        case .asking: return .asking
        case .finished(.succeeded): return .done
        case .finished(.cancelled): return .stopped
        case .finished: return .failed
        }
    }

    private static func line(_ phase: AgentActivityState.Phase, runnerPhase: AgentRunner.Phase,
                             log: [AgentLogEntry]) -> String {
        switch phase {
        case .thinking:
            if case .runningApp = runnerPhase { return "Testing the app…" }
            return "Thinking…"
        case .editing:
            let file = log.reversed().lazy.compactMap { entry -> String? in
                switch entry.kind {
                case .fileWritten(let name, _, _, _), .fileDeleted(let name): return name
                default: return nil
                }
            }.first
            return file.map { "Editing \($0)" } ?? "Editing files…"
        case .building:
            guard case .build(false, let n, _)? = log.last(where: { if case .build = $0.kind { true } else { false } })?.kind,
                  n > 0 else { return "Building…" }
            return "Rebuilding after fixing \(n) \(n == 1 ? "error" : "errors")"
        case .asking:
            switch log.last(where: { entry in
                switch entry.kind { case .askedQuestions, .askedNetworkAccess: true; default: false }
            })?.kind {
            case .askedQuestions(let n)?: return "\(n) \(n == 1 ? "question" : "questions") for you"
            case .askedNetworkAccess(let domain)?: return "Allow \(domain)?"
            default: return "Needs your answer"
            }
        case .readyToTest: return "Ready for you to test"
        case .done:
            if case .finished(.answered) = runnerPhase { return "Answered" }
            return "Built successfully"
        case .failed: return "Couldn't finish the request"
        case .stopped: return "Stopped"
        }
    }

    static func truncated(_ text: String) -> String {
        guard text.utf8.count > maxLineBytes else { return text }
        let ellipsis = "…"
        var budget = maxLineBytes - ellipsis.utf8.count
        var kept = ""
        for character in text {
            let size = String(character).utf8.count
            guard size <= budget else { break }
            kept.append(character); budget -= size
        }
        return kept + ellipsis
    }
}
