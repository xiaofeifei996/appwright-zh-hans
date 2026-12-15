import Foundation

/// Lays out what "Export Results" shares: `eval.json`, and for each run that happened its `agent.json` and final
/// screenshot under `runs/`. The host zips the staging folder.
public enum EvalExport {
    public enum ExportError: Error, Equatable {
        /// A result named a path that isn't plain components under the runs folder.
        case unsafePath(String)
    }

    public static func stage(record: EvalRecord, runsRoot: URL, into staging: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try record.encoded().write(to: staging.appendingPathComponent("eval.json"), options: .atomic)
        let runsOut = staging.appendingPathComponent("runs")
        for result in record.results where !result.skipped {
            var paths: [[String]] = []
            if let folder = result.runFolder { paths.append(try components(folder, exactly: 1) + ["agent.json"]) }
            if let shot = result.screenshot { paths.append(try components(shot)) }
            for path in paths { copy(path, from: runsRoot, to: runsOut) }
        }
    }

    /// Plain, non-empty names only: no `.`, `..` or empty parts (so no absolute paths or doubled slashes).
    private static func components(_ path: String, exactly count: Int? = nil) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let isPlain = !path.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard isPlain, count.map({ parts.count == $0 }) ?? true else { throw ExportError.unsafePath(path) }
        return parts
    }

    /// Copies one regular file; a missing file or a symlink is skipped, so nothing outside the runs folder gets in.
    private static func copy(_ path: [String], from root: URL, to destination: URL) {
        let fm = FileManager.default
        let source = path.reduce(root) { $0.appendingPathComponent($1) }
        let target = path.reduce(destination) { $0.appendingPathComponent($1) }
        guard (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try? fm.copyItem(at: source, to: target)
    }
}
