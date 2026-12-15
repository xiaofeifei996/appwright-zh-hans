import Foundation

/// The single user message a review starts from: what the user asked for, what the request changed (a unified diff), and
/// the full current text of the changed Swift files, within a size budget. Pure: the sources come in, text goes out.
public enum AgentReviewInput {
    public struct Caps: Equatable, Sendable {
        /// The most a file's diff, or its full text, may take.
        public var perFileBytes: Int
        /// The most the diffs and file texts together may take.
        public var totalBytes: Int
        public init(perFileBytes: Int = 20_000, totalBytes: Int = 80_000) {
            self.perFileBytes = perFileBytes; self.totalBytes = totalBytes
        }
    }

    /// One-line notes for what a request changed besides Swift sources, from its log: assets, packages, the app's name.
    public static func otherChanges(in log: [AgentLogEntry]) -> [String] {
        log.compactMap { entry in
            switch entry.kind {
            case .assetWritten(let name, _, _, _): "Asset written: \(name)"
            case .assetDownloaded(let name, _, _): "Asset downloaded: \(name)"
            case .assetDeleted(let name): "Asset deleted: \(name)"
            case .addedToApp(_, let asset, _): "Attachment added as asset: \(asset)"
            case .addedPackage(let name, let tag, _): "Package added: \(name) \(tag)"
            case .removedPackage(let name): "Package removed: \(name)"
            case .renamedApp(let name): "App renamed to: \(name)"
            default: nil
            }
        }
    }

    /// `before` and `after` map file names to their text; a name missing from one side is an added or deleted file.
    /// `otherChanges` are one-line notes for what a diff can't show: assets, packages, the icon, the app's name.
    public static func make(intent: String, before: [String: String], after: [String: String],
                            otherChanges: [String], caps: Caps = Caps()) -> String {
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        var spent = 0
        var diffs: [String] = [], texts: [(name: String, text: String)] = []
        var omitted: [String: String] = [:]
        func fits(_ bytes: Int) -> Bool { bytes <= caps.perFileBytes && spent + bytes <= caps.totalBytes }
        func reason(_ bytes: Int) -> String { bytes > caps.perFileBytes ? "too large" : "over the size budget" }

        for name in changed {
            let diff = UnifiedDiff.make(name: name, before: before[name], after: after[name])
            let diffBytes = diff.utf8.count
            guard fits(diffBytes) else { omitted[name] = reason(diffBytes); continue }
            var fileBytes = diffBytes
            let text = name.hasSuffix(".swift") ? after[name] : nil
            if let text {
                let textBytes = text.utf8.count
                if textBytes <= caps.perFileBytes, spent + fileBytes + textBytes <= caps.totalBytes {
                    fileBytes += textBytes; texts.append((name, text))
                } else {
                    omitted[name] = "full text \(reason(textBytes)); the diff is above"
                }
            }
            spent += fileBytes
            diffs.append(diff)
        }

        var out = "## What the user asked for\n\(intent)\n\n## What changed\n"
        out += diffs.isEmpty ? "No file diffs fit in this message.\n" : "~~~~diff\n\(diffs.joined())~~~~\n"
        if !texts.isEmpty {
            out += "\n## Current text of the changed Swift files\n"
            for (name, text) in texts { out += "\n### \(name)\n~~~~swift\n\(text.hasSuffix("\n") ? text : text + "\n")~~~~\n" }
        }
        if !otherChanges.isEmpty { out += "\n## Other changes\n" + otherChanges.map { "- \($0)\n" }.joined() }
        if !omitted.isEmpty {
            out += "\n## Not shown\nRead these with the tools if you need them.\n"
            out += omitted.sorted { $0.key < $1.key }.map { "- \($0.key): \($0.value)\n" }.joined()
        }
        return out
    }
}
