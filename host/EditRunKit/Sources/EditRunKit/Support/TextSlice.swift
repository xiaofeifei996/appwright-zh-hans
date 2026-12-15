import Foundation

/// Turns the first bytes of a text file into the string the model reads, with a note when the file was cut.
public enum TextSlice {
    /// `data` is the first `limit` bytes of a file of `totalBytes`. Nil when it isn't valid UTF-8.
    public static func text(from data: Data, totalBytes: Int, limit: Int) -> String? {
        var data = data
        let truncated = totalBytes > limit
        // A cut can land inside a multi-byte character; drop the partial tail so the rest still decodes.
        var text = String(data: data, encoding: .utf8)
        var trimmed = 0
        while text == nil, truncated, trimmed < 3, !data.isEmpty {
            data.removeLast(); trimmed += 1
            text = String(data: data, encoding: .utf8)
        }
        guard var result = text else { return nil }
        if truncated { result += "\n" + note(limit: limit, totalBytes: totalBytes) }
        return result
    }

    public static func note(limit: Int, totalBytes: Int) -> String {
        "[Truncated: showing \(AssetSize.label(limit)) of \(AssetSize.label(totalBytes))]"
    }
}
