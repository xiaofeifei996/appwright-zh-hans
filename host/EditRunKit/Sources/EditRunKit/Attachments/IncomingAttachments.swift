import Foundation
import Observation

/// Files waiting to join a project's chat draft, handed over from outside the chat: today, the screenshot the run bar
/// takes of the running app. The chat takes them the next time it is on screen (`take`) and adds a chip for each,
/// through the same staging as a picked file. Nothing here sends anything.
@MainActor @Observable
public final class IncomingAttachments {
    public enum Outcome: Equatable, Sendable {
        case queued
        /// The chat predates attachments and can't be replaced while the agent works.
        case chatBusy
        case failed
    }

    public static let screenshotName = "Screenshot.png"

    public private(set) var files: [URL] = []
    @ObservationIgnored private let stagingRoot: URL

    public init(stagingRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("incoming-attachments")) {
        self.stagingRoot = stagingRoot
    }

    /// Queues `png` as `Screenshot.png`. A chat that predates attachments gets a new chat first (`startNewChat` says
    /// whether it did). A running agent doesn't stop this: the chip goes into the draft and is sent when the user wants.
    public func receiveScreenshot(_ png: Data, thread: AgentThread?, isRunning: Bool,
                                  startNewChat: () -> Bool) -> Outcome {
        if !AgentThread.supportsAttachments(of: thread) {
            guard startNewChat() else { return isRunning ? .chatBusy : .failed }
        }
        let folder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(Self.screenshotName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: file, options: .atomic)
        } catch { return .failed }
        files.append(file)
        return .queued
    }

    /// Hands the queued files to the chat and empties the inbox.
    public func take() -> [URL] {
        defer { files = [] }
        return files
    }
}
