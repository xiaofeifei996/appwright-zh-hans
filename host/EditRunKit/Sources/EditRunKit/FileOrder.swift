import Foundation

/// Pure reordering for drag-and-drop in the file list.
public enum FileOrder {
    /// Moves `file` so it takes `target`'s position (others shift). Unknown names or a drop on itself change nothing.
    public static func moving(_ file: String, onto target: String, in files: [String]) -> [String] {
        guard file != target, let from = files.firstIndex(of: file), let to = files.firstIndex(of: target) else { return files }
        var result = files
        result.remove(at: from)
        result.insert(file, at: to)
        return result
    }
}
