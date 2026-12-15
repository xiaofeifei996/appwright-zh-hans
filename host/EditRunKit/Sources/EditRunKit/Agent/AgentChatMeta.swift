import Foundation

/// Where a chat's title came from. A user's rename is never overwritten by a generated one.
public enum TitleSource: String, Codable, Equatable, Sendable {
    case model, prompt, user
}

/// The sidecar describing one chat: `agent/meta.json` for the active chat, `agent/history/<id>/meta.json` for an
/// archived one. It is derived data; a missing or damaged file is rebuilt from the thread.
public struct AgentChatMeta: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String?
    public var titleSource: TitleSource?
    public var createdAt: Date
    public var updatedAt: Date
    public var requestCount: Int

    public init(id: UUID, title: String? = nil, titleSource: TitleSource? = nil,
                createdAt: Date, updatedAt: Date, requestCount: Int) {
        self.id = id; self.title = title; self.titleSource = titleSource
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.requestCount = requestCount
    }

    /// The meta a thread implies. The title and its source come from `keeping`; times come from the requests
    /// (`now` when there are none).
    public static func derived(from thread: AgentThread, id: UUID, keeping existing: AgentChatMeta?,
                               now: Date = Date()) -> AgentChatMeta {
        let first = thread.requests.first?.startedAt
        let last = thread.requests.last.map { $0.startedAt.addingTimeInterval($0.wallTimeSeconds) }
        return AgentChatMeta(id: id, title: existing?.title, titleSource: existing?.titleSource,
                             createdAt: first ?? existing?.createdAt ?? now, updatedAt: last ?? existing?.updatedAt ?? now,
                             requestCount: thread.requests.count)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Nil when the file is missing, unreadable, corrupt or carries a value this version doesn't know. Never throws.
    public static func read(_ url: URL) -> AgentChatMeta? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(AgentChatMeta.self, from: data)
    }

    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.makeEncoder().encode(self).write(to: url, options: .atomic)
    }
}
