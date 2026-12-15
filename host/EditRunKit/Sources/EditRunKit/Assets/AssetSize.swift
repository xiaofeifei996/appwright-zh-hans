import Foundation

/// The caps on project assets, in bytes. One place so the tools, the downloader, the prompt and the tests agree.
public enum AssetLimits {
    public static let writeBytes = 1 << 20
    public static let downloadBytes = 10 << 20
    public static let projectBytes = 50 << 20
    public static let textReadBytes = 64 << 10
    public static let maxDownloadsPerRequest = 10
    public static let maxRedirects = 3
}

/// A fixed, locale-independent size label used by tools, log rows and the UI: `512 B`, `4 KB`, `1.2 MB`.
public enum AssetSize {
    public static func label(_ bytes: Int) -> String {
        let kb = 1024, mb = 1024 * 1024
        if bytes < kb { return "\(bytes) B" }
        let wholeKB = (bytes + kb / 2) / kb
        if wholeKB < kb { return "\(wholeKB) KB" }
        return String(format: "%.1f MB", Double(bytes) / Double(mb))
    }
}
