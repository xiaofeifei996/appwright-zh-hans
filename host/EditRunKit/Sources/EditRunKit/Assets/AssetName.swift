import Foundation

/// What an asset is, from its extension. Drives text reading, thumbnails and the content check.
public enum AssetKind: String, Equatable, Sendable, CaseIterable, Codable {
    case image, text, audio, video, font, pdf, model

    static let extensions: [String: AssetKind] = [
        "png": .image, "jpg": .image, "jpeg": .image, "gif": .image, "heic": .image, "webp": .image,
        "json": .text, "txt": .text, "csv": .text, "md": .text,
        "strings": .text, "stringsdict": .text, "xcstrings": .text,
        "mp3": .audio, "m4a": .audio, "wav": .audio, "caf": .audio,
        "mp4": .video, "mov": .video,
        "ttf": .font, "otf": .font,
        "pdf": .pdf,
        "mlmodel": .model,
    ]

    public init?(fileName: String) {
        guard let kind = Self.extensions[AssetName.fileExtension(of: fileName)] else { return nil }
        self = kind
    }

    public var isText: Bool { self == .text }
    public var isImage: Bool { self == .image }
}

/// One non-Swift file in a project's `Assets/` folder.
public struct ProjectAsset: Equatable, Sendable {
    public let name: String
    public let bytes: Int
    public let kind: AssetKind
    public init(name: String, bytes: Int, kind: AssetKind) {
        self.name = name; self.bytes = bytes; self.kind = kind
    }
}

/// The asset name rule: a flat name, `^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$`, with an allowed extension.
public enum AssetName {
    public static let maxLength = 64

    public struct Validated: Equatable, Sendable {
        /// The name to use: the existing asset's spelling when this overwrites one that differs only in case.
        public let name: String
        public let kind: AssetKind
        public let isOverwrite: Bool
    }

    public static func fileExtension(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    public static func validate(_ name: String, existingAssets: [String], swiftFiles: [String]) -> Result<Validated, ToolInputError> {
        guard isPlainName(name) else {
            return .failure(ToolInputError("\"\(name)\" is not a valid asset name. Use 1 to \(maxLength) letters, digits, underscores, dots or hyphens, "
                + "starting with a letter, digit or underscore, with no folders."))
        }
        guard let kind = AssetKind(fileName: name) else {
            let allowed = AssetKind.extensions.keys.sorted().joined(separator: ", ")
            return .failure(ToolInputError("\"\(name)\" needs one of these extensions: \(allowed)."))
        }
        if swiftFiles.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return .failure(ToolInputError("\"\(name)\" clashes with a Swift file of the same name."))
        }
        let existing = existingAssets.first { $0.caseInsensitiveCompare(name) == .orderedSame }
        return .success(Validated(name: existing ?? name, kind: kind, isOverwrite: existing != nil))
    }

    /// ASCII only, checked by hand so there is no regex dependency.
    static func isPlainName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard (1...maxLength).contains(scalars.count) else { return false }
        func alnum(_ s: Unicode.Scalar) -> Bool {
            (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
        }
        guard alnum(scalars[0]) || scalars[0] == "_" else { return false }
        return scalars.dropFirst().allSatisfy { alnum($0) || $0 == "_" || $0 == "." || $0 == "-" }
    }
}
