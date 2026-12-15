import Foundation

public struct GrepQuery: Equatable, Sendable {
    public let pattern: String
    /// Limits the search to one file by name; nil searches every source.
    public let file: String?
    public let isRegex: Bool
    public let maxResults: Int
    public init(pattern: String, file: String?, isRegex: Bool, maxResults: Int) {
        self.pattern = pattern; self.file = file; self.isRegex = isRegex; self.maxResults = maxResults
    }
}

public struct GrepSource: Equatable, Sendable {
    public let name: String
    public let text: String
    public init(name: String, text: String) { self.name = name; self.text = text }
}

public struct GrepResult: Equatable, Sendable {
    /// `File.swift:42: <line>`, in source order.
    public let hits: [String]
    /// Matches beyond the cap.
    public let overflow: Int

    public func render() -> String {
        guard !hits.isEmpty else { return "No matches." }
        return (hits + (overflow > 0 ? ["\(overflow) more matches"] : [])).joined(separator: "\n")
    }
}

/// Line search over a project's text, for `grep_files`. Pure: the executor supplies the sources.
public enum GrepFiles {
    public static let defaultMaxResults = 50
    public static let maxRegexLength = 200
    public static let maxLineLength = 200

    /// Why a query can't run, written for the model, or nil when it is fine.
    public static func validate(_ query: GrepQuery) -> ToolInputError? {
        guard !query.pattern.isEmpty else { return ToolInputError("The pattern for grep_files is empty. Give the text or regex to look for.") }
        guard query.isRegex else { return nil }
        guard query.pattern.count <= maxRegexLength else {
            return ToolInputError("The regex is \(query.pattern.count) characters; grep_files allows at most \(maxRegexLength). Use a shorter pattern.")
        }
        if (try? NSRegularExpression(pattern: query.pattern, options: .caseInsensitive)) == nil {
            return ToolInputError("The regex \"\(query.pattern)\" is not valid. Fix it, or search without regex.")
        }
        return nil
    }

    /// Only this much of a line is matched. A minified asset is one huge line, and a regex over it can backtrack for hours.
    public static let maxMatchedLine = 4_096
    /// How long one search may run before it is abandoned.
    public static let timeLimit: TimeInterval = 1.5
    public static let tooSlowMessage = "That pattern is too slow; simplify it."
    public static let cancelledMessage = "The search was cancelled."

    private struct Stopped: Error { let message: String }

    /// Searches `sources` line by line. Stops with a "too slow" error once `timeLimit` has passed on `now` (checked between
    /// lines and, for a regex, while it is matching) and with a "cancelled" error when `isCancelled` says so.
    public static func search(_ query: GrepQuery, in sources: [GrepSource], now: @escaping () -> Date = Date.init,
                              isCancelled: @escaping () -> Bool = { Task.isCancelled }) -> Result<GrepResult, ToolInputError> {
        if let error = validate(query) { return .failure(error) }
        let scoped: [GrepSource]
        if let file = query.file {
            scoped = sources.filter { $0.name == file }
            guard !scoped.isEmpty else {
                return .failure(ToolInputError("No file named \"\(file)\" to search. Call list_files for the names."))
            }
        } else {
            scoped = sources
        }
        let deadline = now().addingTimeInterval(timeLimit)
        let shouldStop: () -> String? = {
            if isCancelled() { return cancelledMessage }
            return now() >= deadline ? tooSlowMessage : nil
        }
        let matches = matcher(for: query, shouldStop: shouldStop)
        let cap = min(max(query.maxResults, 1), defaultMaxResults)
        var hits: [String] = []
        var total = 0
        do {
            for source in scoped {
                for (index, line) in source.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    if let reason = shouldStop() { throw Stopped(message: reason) }
                    guard try matches(String(line.prefix(maxMatchedLine))) else { continue }
                    total += 1
                    if hits.count < cap {
                        let shown = line.trimmingCharacters(in: .whitespaces).prefix(maxLineLength)
                        hits.append("\(source.name):\(index + 1): \(shown)")
                    }
                }
            }
        } catch let stopped as Stopped {
            return .failure(ToolInputError(stopped.message))
        } catch {
            return .failure(ToolInputError(tooSlowMessage))
        }
        return .success(GrepResult(hits: hits, overflow: total - hits.count))
    }

    /// Whether a line matches. A regex reports progress while it matches, so a runaway one can be abandoned mid-line.
    private static func matcher(for query: GrepQuery, shouldStop: @escaping () -> String?) -> (String) throws -> Bool {
        if query.isRegex, let regex = try? NSRegularExpression(pattern: query.pattern, options: .caseInsensitive) {
            return { line in
                var matched = false
                var stopped: String?
                regex.enumerateMatches(in: line, options: [.reportProgress], range: NSRange(line.startIndex..., in: line)) { match, flags, stop in
                    if flags.contains(.progress) {
                        if let reason = shouldStop() { stopped = reason; stop.pointee = true }
                    } else if match != nil {
                        matched = true
                        stop.pointee = true
                    }
                }
                if let stopped { throw Stopped(message: stopped) }
                return matched
            }
        }
        return { line in line.range(of: query.pattern, options: .caseInsensitive) != nil }
    }
}
