import Foundation

/// A project's notes for the agent, `agent/notes.md`: its purpose, decisions and what the user asked it to remember.
/// The build never sees the file, and a new chat starts knowing it because every request's message carries it.
public struct ProjectNotes: Sendable {
    public static let maxBytes = 4096
    static let fileName = "notes.md"

    public enum Error: Swift.Error, Equatable, LocalizedError {
        case tooLarge(bytes: Int)
        public var errorDescription: String? {
            switch self {
            case .tooLarge(let bytes):
                "The notes are \(bytes) bytes; the limit is \(ProjectNotes.maxBytes). Send shorter notes: keep only what is durable."
            }
        }
    }

    private let url: URL

    public init(projectDir: URL) {
        url = projectDir.appendingPathComponent("agent").appendingPathComponent(Self.fileName)
    }

    /// The notes, or nil when there are none.
    public func read() -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return text
    }

    /// Replaces the notes. Empty or whitespace-only contents clear them; anything over the byte cap is refused and the
    /// old notes stay.
    public func write(_ contents: String) throws {
        if contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return try clear() }
        let bytes = contents.utf8.count
        guard bytes <= Self.maxBytes else { throw Error.tooLarge(bytes: bytes) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url, options: .atomic)
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
