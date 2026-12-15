import EditRunKit
import Foundation

extension AgentChatSession {
    /// Whether the chat can take attachments: its frozen tool list must have the attachment tools, so a chat begun
    /// before they existed offers no paperclip.
    var supportsAttachments: Bool { AgentThread.supportsAttachments(of: chat.thread) }

    /// Where this project's attached files live, for thumbnails.
    var attachmentDirectory: URL { deps.store.attachmentStore(for: projectID).directory }

    /// Queues the app's screenshot as a chip in this chat's draft; the chat's composer picks it up when it is on screen.
    /// A chat from before attachments starts a new chat first (the old one stays in the chat list). Never sends.
    func receiveScreenshot(_ png: Data) -> IncomingAttachments.Outcome {
        if chat.thread == nil { load() }
        return incoming.receiveScreenshot(png, thread: chat.thread, isRunning: isRunning, startNewChat: {
            guard !isRunning else { return false }
            newChat()
            return lastError == nil
        })
    }

    /// Sends `prompt` with the staged files, moving them into the project's `Attachments/` first. Returns whether the
    /// request started. On false nothing was moved and the caller keeps its text and chips: `lastError` or `needsKey`
    /// says why when it is something the user can fix (a full project, a missing key).
    @discardableResult
    func send(_ prompt: String, staged: [StagedAttachment]) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if chat.thread == nil { load() }
        guard !text.isEmpty, !isRunning, pendingAsk == nil, unusableReason == nil else { return false }
        guard hasKeyForNextRequest else { needsKey = true; return false }
        var refs: [AttachmentRef] = []
        if !staged.isEmpty {
            do {
                refs = try deps.store.attachmentStore(for: projectID).commit(staged)
            } catch let reject as AttachmentReject {
                lastError = reject.reason
                return false
            } catch {
                lastError = "Couldn't attach the files: \(error.localizedDescription)"
                return false
            }
        }
        send(text, attachments: refs)
        return true
    }
}
