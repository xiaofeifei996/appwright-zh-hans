import Foundation

/// What `-assets-probe` records about one download attempt. `connections` counts the requests that reached the
/// network fetcher: a blocked URL must leave it at 0.
public struct AssetsProbeEntry: Codable, Equatable, Sendable {
    public let url: String
    public let downloaded: Bool
    public let bytes: Int
    public let connections: Int
    public let elapsedMilliseconds: Int
    /// The refusal's message for a failed attempt.
    public let detail: String?
    public init(url: String, downloaded: Bool, bytes: Int, connections: Int, elapsedMilliseconds: Int, detail: String?) {
        self.url = url; self.downloaded = downloaded; self.bytes = bytes; self.connections = connections
        self.elapsedMilliseconds = elapsedMilliseconds; self.detail = detail
    }
}

/// Pass/fail for the real-network assets probe: one pinned public-domain picture must download through the real
/// fetcher and resolver, and two local addresses must be refused before any connection is made.
public enum AssetsProbeVerdict {
    /// Wikimedia Commons "Red Pencil Icon.png": a 16x16, 269-byte PNG released under CC0.
    public static let imageURL = "https://upload.wikimedia.org/wikipedia/commons/7/74/Red_Pencil_Icon.png"
    public static let blockedURLs = ["https://localhost/x.png", "https://127.0.0.1/x.png"]
    public static let maxImageBytes = 100_000

    public static var urls: [String] { [imageURL] + blockedURLs }

    public static func evaluate(_ entries: [AssetsProbeEntry]) -> (pass: Bool, reasons: [String]) {
        guard entries.count == urls.count else {
            return (false, ["\(entries.count) attempts completed, expected \(urls.count)"])
        }
        var reasons: [String] = []
        let image = entries[0]
        if !image.downloaded { reasons.append("the picture did not download: \(image.detail ?? "no reason given")") }
        if image.downloaded && (image.bytes <= 0 || image.bytes > maxImageBytes) {
            reasons.append("the picture is \(image.bytes) bytes, outside 1...\(maxImageBytes)")
        }
        if image.connections < 1 { reasons.append("the picture download never reached the network") }
        for blocked in entries.dropFirst() {
            if blocked.downloaded { reasons.append("\(blocked.url) was downloaded instead of blocked") }
            if blocked.connections != 0 { reasons.append("\(blocked.url) reached the network \(blocked.connections) times before being refused") }
        }
        return (reasons.isEmpty, reasons)
    }
}
