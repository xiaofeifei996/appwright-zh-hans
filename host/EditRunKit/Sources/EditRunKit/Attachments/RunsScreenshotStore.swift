import Foundation

/// Reads stored screenshots from the agent's runs folder. A ref names its file relative to `root`; anything that
/// resolves outside it (`..`, an absolute path, a symlink) or isn't a `shot.jpg` is refused, since thread files
/// come back off disk and aren't trusted.
public struct RunsScreenshotStore: ScreenshotStore {
    /// More than a fitted JPEG can reach (about 1.15 MP); a bigger file isn't ours.
    public static let defaultMaxBytes = 4_000_000
    public static let fileName = "shot.jpg"

    private let root: URL
    private let maxBytes: Int

    public init(root: URL, maxBytes: Int = defaultMaxBytes) { self.root = root; self.maxBytes = maxBytes }

    public func read(_ ref: ScreenshotRef) -> Data? {
        guard let url = resolve(ref.file) else { return nil }
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    /// `shot.jpg`, or a step's `step-<n>.jpg` (P-11, `AgentAppCheckRunner`).
    static func isShotName(_ name: String) -> Bool {
        name == fileName || name.wholeMatch(of: #/step-[0-9]{1,3}\.jpg/#) != nil
    }

    private func resolve(_ relative: String) -> URL? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.last.map({ Self.isShotName(String($0)) }) == true, !relative.hasPrefix("/"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let url = root.appendingPathComponent(relative)
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let real = url.resolvingSymlinksInPath().standardizedFileURL.path
        return real.hasPrefix(base + "/") ? url : nil
    }
}
