import Foundation

/// What the chat does with steering text a request ended without delivering. A request that finished (built, answered,
/// or ended without a build) sends it on as the next request, so nothing the user added is lost. One that failed or
/// was cancelled gives it back to the composer, where the user decides.
public enum AgentSteerFollowUp: Equatable, Sendable {
    case none
    case send(String)
    case returnToComposer(String)

    public static func after(_ outcome: AgentRunner.Outcome?, leaving notes: [QueuedNote]) -> AgentSteerFollowUp {
        guard !notes.isEmpty else { return .none }
        let text = notes.map(\.text).joined(separator: "\n\n")
        switch outcome {
        case .succeeded?, .answered?, .endedWithoutBuild?: return .send(text)
        default: return .returnToComposer(text)
        }
    }
}
