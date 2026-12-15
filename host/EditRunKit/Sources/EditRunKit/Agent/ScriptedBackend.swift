import Foundation

/// Deterministic backend for tests and the on-device `-agent-e2e` harness: returns queued turns or
/// errors in order, and records every request it receives.
public final class ScriptedBackend: AgentBackend, @unchecked Sendable {
    public enum Step: Sendable {
        case turn(AgentTurn)
        case failure(any Error)
        /// Suspends until the calling task is cancelled, then throws `CancellationError`.
        case hang
    }

    public struct Request: Equatable, Sendable {
        public let system: String
        public let messages: [AgentMessage]
        public let tools: [ToolSpec]
    }

    public struct Exhausted: Error, Equatable {}

    private let lock = NSLock()
    private var queue: [Step]
    private var recorded: [Request] = []
    private let streamsToolInput: Bool
    private let chunkDelay: Duration

    /// With `streamsToolInput`, each `write_file` call in a turn streams its input as growing previews, a chunk at a
    /// time and `chunkDelay` apart, the way a live model types it. Off by default: tests see only text deltas.
    public init(_ steps: [Step], streamsToolInput: Bool = false, chunkDelay: Duration = .zero) {
        queue = steps; self.streamsToolInput = streamsToolInput; self.chunkDelay = chunkDelay
    }

    private static let chunkCharacters = 80

    public var requests: [Request] { lock.lock(); defer { lock.unlock() }; return recorded }

    public func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
                     onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        let step: Step? = {
            lock.lock(); defer { lock.unlock() }
            recorded.append(Request(system: system, messages: messages, tools: tools))
            return queue.isEmpty ? nil : queue.removeFirst()
        }()
        switch step {
        case nil: throw Exhausted()
        case .failure(let error): throw error
        case .hang:
            try await Task.sleep(nanoseconds: UInt64.max)
            throw CancellationError()
        case .turn(let turn):
            for case .text(let text) in turn.content { onDelta(.text(text)) }
            if streamsToolInput { try await streamWrites(of: turn, onDelta: onDelta) }
            return turn
        }
    }

    private func streamWrites(of turn: AgentTurn, onDelta: @Sendable (AgentDelta) -> Void) async throws {
        for (index, block) in turn.content.enumerated() {
            guard case .toolUse(_, let tool, _, let raw) = block, ToolInputPreview.streamedTools.contains(tool) else { continue }
            onDelta(.toolStart(name: tool))
            var scanner = PartialToolInputScanner()
            let pieces = stride(from: 0, to: raw.count, by: Self.chunkCharacters).map { start -> String in
                let from = raw.index(raw.startIndex, offsetBy: start)
                return String(raw[from..<(raw.index(from, offsetBy: Self.chunkCharacters, limitedBy: raw.endIndex) ?? raw.endIndex)])
            }
            for (n, piece) in pieces.enumerated() {
                scanner.feed(piece)
                let preview = ToolInputPreview(index: index, tool: tool, name: scanner.name, tailLines: scanner.tailLines,
                                               lineCount: scanner.lineCount, isFinal: n == pieces.count - 1,
                                               contents: scanner.contents)
                if !preview.isEmpty { onDelta(.toolInput(preview)) }
                if chunkDelay > .zero { try await Task.sleep(for: chunkDelay) }
            }
        }
    }
}
