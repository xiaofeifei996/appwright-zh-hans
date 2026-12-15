import Foundation

/// Where the "sent to Anthropic" caption's seen flag is kept: `UserDefaults` in the app, a fake in tests.
public protocol AttachmentNoticeStoring: AnyObject {
    var hasSeenNotice: Bool { get set }
}

public final class UserDefaultsAttachmentNotice: AttachmentNoticeStoring {
    static let key = "attachmentNoticeSeen"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public var hasSeenNotice: Bool {
        get { defaults.bool(forKey: Self.key) }
        set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// The files picked for the message being written: a row of chips above the text field. A value type, so the
/// composer's state can be checked without a view. Each chip holds a staged copy (or the reason it was refused).
public struct AttachmentDraft: Equatable, Sendable {
    public static let noticeText = "Attachments are sent to Anthropic with your request."

    public struct Chip: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case ready(StagedAttachment)
            case rejected(AttachmentReject)
        }
        public let id: UUID
        /// The name the user sees: the file's own name.
        public let name: String
        public let state: State
        /// The staged copy to delete when the chip goes away, if one exists. A message-limit reject still holds one.
        public let stagedURL: URL?

        /// The one-line reason, for a rejected chip.
        public var reason: String? {
            if case .rejected(let reject) = state { reject.reason } else { nil }
        }
        public var staged: StagedAttachment? {
            if case .ready(let file) = state { file } else { nil }
        }
    }

    public private(set) var chips: [Chip] = []
    /// Files picked but still being copied into staging. They have no chip yet, and a send now would leave them behind.
    public private(set) var pendingFiles = 0

    public init() {}

    public var isEmpty: Bool { chips.isEmpty && pendingFiles == 0 }
    public var isStaging: Bool { pendingFiles > 0 }

    public mutating func beginStaging(_ count: Int) { pendingFiles += max(count, 0) }
    /// Never goes below zero: a copy that outlives `discard()` finishes against a fresh draft.
    public mutating func finishStaging(_ count: Int) { pendingFiles = max(pendingFiles - max(count, 0), 0) }
    /// What a send carries: the chips that were accepted, in order.
    public var readyFiles: [StagedAttachment] { chips.compactMap(\.staged) }
    public var stagedURLs: [URL] { chips.compactMap(\.stagedURL) }

    /// Adds the result of staging a picked file. A fifth accepted file becomes a rejected chip instead.
    @discardableResult
    public mutating func add(name: String, _ result: Result<StagedAttachment, AttachmentReject>, id: UUID = UUID()) -> Chip {
        let chip: Chip
        switch result {
        case .failure(let reject):
            chip = Chip(id: id, name: name, state: .rejected(reject), stagedURL: nil)
        case .success(let file) where readyFiles.count >= AttachmentLimits.maxPerMessage:
            chip = Chip(id: id, name: name, state: .rejected(.tooMany(AttachmentLimits.maxPerMessage)), stagedURL: file.url)
        case .success(let file):
            chip = Chip(id: id, name: name, state: .ready(file), stagedURL: file.url)
        }
        chips.append(chip)
        return chip
    }

    /// Takes a chip out and returns it, so the caller can delete its staged copy.
    @discardableResult
    public mutating func remove(_ id: UUID) -> Chip? {
        guard let index = chips.firstIndex(where: { $0.id == id }) else { return nil }
        return chips.remove(at: index)
    }

    /// A message needs text, whatever is attached. Rejected chips are dropped from the send, never block it, but files
    /// still being staged do: the send would carry only the ones that finished.
    public func canSend(text: String) -> Bool {
        !isStaging && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The caption under the chips: shown while files are attached, until a send has carried some.
    public func showsNotice(_ store: any AttachmentNoticeStoring) -> Bool {
        !readyFiles.isEmpty && !store.hasSeenNotice
    }

    public func markNoticeSeen(_ store: any AttachmentNoticeStoring) {
        guard !readyFiles.isEmpty else { return }
        store.hasSeenNotice = true
    }
}

extension AgentThread {
    /// Whether this chat's frozen tool list has the attachment tools. A chat started before them has no `add_to_app`,
    /// so the composer doesn't offer a paperclip there. A chat with no frozen list yet gets the current one.
    public var supportsAttachments: Bool {
        guard let prefix else { return true }
        return prefix.tools.contains { $0.name == AgentTools.addToAppName }
    }

    public static func supportsAttachments(of thread: AgentThread?) -> Bool { thread?.supportsAttachments ?? true }
}
