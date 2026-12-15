import Foundation

/// Where the launch of a project's latest build stands, for the editor's notices.
public enum LaunchStatus: Equatable, Sendable {
    case none
    /// Installing, signing and starting the guest.
    case preparing
    case running
    /// The guest ran and ended (stopped, crashed, or replaced by a newer build).
    case exited(GuestLaunchRecord.Outcome, detail: String?, ranForMs: Double?)
    /// The guest never started: preflight, signing or the launch itself failed.
    case blocked(GuestLaunchRecord.Outcome, detail: String?)

    public init(_ record: GuestLaunchRecord) {
        switch record.outcome {
        case .launched: self = .running
        case .stopped, .crashed, .replaced:
            self = .exited(record.outcome, detail: Self.crashReason(record) ?? record.detail, ranForMs: record.ranForMs)
        case .launchFailed, .signFailed, .signatureRejected, .certificateMissing, .extensionMissing:
            // A guest that died before its first scene is a failed launch with a crash: the reason beats "exited".
            self = .blocked(record.outcome, detail: Self.crashReason(record) ?? record.detail)
        }
    }

    /// The crash's one-line reason, or nil when there is no crash or it has nothing to say.
    private static func crashReason(_ record: GuestLaunchRecord) -> String? {
        guard let line = record.crash?.reasonLine, !line.isEmpty else { return nil }
        return line
    }

    /// "42 s", "2 min 5 s": how long a guest ran, for the crash notice.
    public static func ranForDescription(ms: Double) -> String {
        let seconds = Int(ms / 1000)
        guard seconds >= 1 else { return "less than a second" }
        let (minutes, rest) = seconds.quotientAndRemainder(dividingBy: 60)
        guard minutes > 0 else { return "\(rest) s" }
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    /// Importing a certificate (from SideStore, AltStore or a .p12 file) can fix this.
    public var needsCertificate: Bool {
        guard case .blocked(let outcome, _) = self else { return false }
        return outcome == .certificateMissing || outcome == .signatureRejected
    }
}
