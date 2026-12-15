import Foundation

/// A screenshot the agent took, by reference: threads and records keep this, never the image bytes.
public struct ScreenshotRef: Equatable, Sendable, Codable {
    /// The run's folder name, `app-run-<n>`.
    public let run: String
    /// Path of the stored JPEG relative to the runs root, e.g. `<ts>-agent-<mod>/app-run-3/shot.jpg`.
    public let file: String
    public let bytes: Int
    public let width: Int
    public let height: Int
    /// The `Screen (393×852 pt):` element summary sent with the image; nil when the guest wrote no usable tree.
    public let screen: String?
    public init(run: String, file: String, bytes: Int, width: Int, height: Int, screen: String?) {
        self.run = run; self.file = file; self.bytes = bytes; self.width = width; self.height = height; self.screen = screen
    }
}

/// One screenshot in an `agent.json` run record.
public struct ScreenshotRecord: Codable, Equatable, Sendable {
    /// The run's folder name, `app-run-<n>`.
    public var runId: String
    public var bytes: Int
    /// The frame came back one colour, so no image was sent.
    public var blank: Bool
    public init(runId: String, bytes: Int, blank: Bool) { self.runId = runId; self.bytes = bytes; self.blank = blank }

    /// The frames a log recorded, in order; nil when there were none.
    static func records(in log: [AgentLogEntry]) -> [ScreenshotRecord]? {
        let found = log.flatMap { entry -> [ScreenshotRecord] in
            if case .ranApp(_, _, _, _, let shot, _, _, _, _, let extra) = entry.kind { [shot].compactMap { $0 } + (extra ?? []) } else { [] }
        }
        return found.isEmpty ? nil : found
    }
}
