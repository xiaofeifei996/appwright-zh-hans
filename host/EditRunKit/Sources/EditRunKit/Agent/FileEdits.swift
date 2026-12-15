import Foundation

/// One `edit_file` replacement: `oldText` must match the file exactly (once, unless `replaceAll`).
public struct FileEdit: Equatable, Sendable {
    public let oldText: String
    public let newText: String
    public let replaceAll: Bool

    public init(oldText: String, newText: String, replaceAll: Bool = false) {
        self.oldText = oldText; self.newText = newText; self.replaceAll = replaceAll
    }
}

/// Why an edit couldn't be applied. `index` is the edit's 1-based position; `message` is written for the model.
public struct FileEditError: Error, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case emptyOldText
        case notFound
        case ambiguous(Int)
        case noChange
    }

    public let index: Int
    public let kind: Kind

    public var message: String {
        let edit = "Edit \(index)"
        return switch kind {
        case .emptyOldText: "\(edit): old_text is empty. Give the exact text to replace."
        case .notFound:
            "\(edit): old_text was not found. It must match the file exactly, including spaces and line breaks; "
                + "call read_file for the current contents and try again."
        case .ambiguous(let count):
            "\(edit): old_text matches \(count) times. Add surrounding lines so it matches once, or set replace_all to true."
        case .noChange: "\(edit): old_text and new_text are the same, so the edit changes nothing."
        }
    }
}

/// Applies `edit_file` edits to a file's text: in order, each to the previous one's result, all or nothing.
/// Matching is on exact UTF-8 bytes, so it never folds canonically equivalent text or splits a "\r\n" pair unseen.
public enum FileEdits {
    public static func apply(_ edits: [FileEdit], to text: String) -> Result<String, FileEditError> {
        var current = Array(text.utf8)
        for (offset, edit) in edits.enumerated() {
            switch apply(edit, to: current, index: offset + 1) {
            case .success(let next): current = next
            case .failure(let error): return .failure(error)
            }
        }
        return .success(String(decoding: current, as: UTF8.self))
    }

    private static func apply(_ edit: FileEdit, to bytes: [UInt8], index: Int) -> Result<[UInt8], FileEditError> {
        let old = Array(edit.oldText.utf8), new = Array(edit.newText.utf8)
        guard !old.isEmpty else { return .failure(FileEditError(index: index, kind: .emptyOldText)) }
        guard old != new else { return .failure(FileEditError(index: index, kind: .noChange)) }
        let matches = occurrences(of: old, in: bytes)
        if matches.isEmpty { return .failure(FileEditError(index: index, kind: .notFound)) }
        if !edit.replaceAll {
            // Overlapping matches count too: "}\n}" in "}\n}\n}" is two places, and picking the first would be a guess.
            let count = occurrences(of: old, in: bytes, overlapping: true).count
            if count > 1 { return .failure(FileEditError(index: index, kind: .ambiguous(count))) }
        }
        return .success(replacing(matches, length: old.count, with: new, in: bytes))
    }

    /// Start offsets of every match, left to right: non-overlapping (what gets replaced) unless `overlapping`.
    private static func occurrences(of needle: [UInt8], in haystack: [UInt8], overlapping: Bool = false) -> [Int] {
        guard needle.count <= haystack.count else { return [] }
        var found: [Int] = []
        var start = 0
        let last = haystack.count - needle.count
        while start <= last {
            if haystack[start] == needle[0], haystack[start..<(start + needle.count)].elementsEqual(needle) {
                found.append(start)
                start += overlapping ? 1 : needle.count
            } else {
                start += 1
            }
        }
        return found
    }

    private static func replacing(_ starts: [Int], length: Int, with replacement: [UInt8], in bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + starts.count * max(0, replacement.count - length))
        var cursor = 0
        for start in starts {
            result.append(contentsOf: bytes[cursor..<start])
            result.append(contentsOf: replacement)
            cursor = start + length
        }
        result.append(contentsOf: bytes[cursor...])
        return result
    }
}
