import Foundation

/// The caps on chat attachments. They have their own quota, apart from the project's asset limits.
public enum AttachmentLimits {
    public static let maxPerMessage = 4
    public static let fileBytes = AssetLimits.downloadBytes
    public static let projectBytes = 50 << 20
    /// How much of a text attachment reaches the model with the user's message.
    public static let textBlockBytes = 16 << 10
    /// The model's own `view_attachment` reads of a text file.
    public static let viewTextBytes = AssetLimits.textReadBytes
}

/// Why a file can't be attached or imported. `reason` is the one line shown on the chip.
public enum AttachmentReject: Error, Equatable, Sendable {
    case unsupportedType(String)
    case tooLarge(Int)
    case contentMismatch(String)
    case unreadable
    case tooMany(Int)
    case projectFull

    public var reason: String {
        switch self {
        case .unsupportedType(let ext):
            ext.isEmpty ? "This file has no supported type." : "Can't attach .\(ext) files."
        case .tooLarge(let bytes):
            "Too large (\(AssetSize.label(bytes))); the limit is \(AssetSize.label(AttachmentLimits.fileBytes))."
        case .contentMismatch(let expected):
            "This file isn't \(expected)."
        case .unreadable:
            "Couldn't read this file."
        case .tooMany(let max):
            "\(max) files per message."
        case .projectFull:
            "Attachment storage is full (\(AssetSize.label(AttachmentLimits.projectBytes)))."
        }
    }
}
