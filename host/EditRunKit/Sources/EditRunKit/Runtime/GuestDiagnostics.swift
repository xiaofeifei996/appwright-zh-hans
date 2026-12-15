import Foundation

/// One main-thread hang the guest's watchdog recorded (`osw_watch.c`).
public struct GuestHang: Equatable, Sendable {
    public var ms: Int
    /// The app was still hung when the file was last written.
    public var isOngoing: Bool
    public var frames: [String]
    public init(ms: Int, isOngoing: Bool = false, frames: [String] = []) {
        self.ms = ms; self.isOngoing = isOngoing; self.frames = frames
    }
}

/// What the guest wrote next to `output.log` besides its output (P-11): Logger/os_log entries (`oslog.txt`, GuestDiag.m),
/// main-thread hangs (`hangs.txt`) and its memory peak (`memory.txt`). Every file is guest-written, so each is read
/// confined and size-capped, and anything malformed is dropped rather than reported.
public struct GuestDiagnostics: Equatable, Sendable {
    public static let oslogFileName = "oslog.txt"
    public static let hangsFileName = "hangs.txt"
    public static let memoryFileName = "memory.txt"
    /// The guest caps `oslog.txt` at 64 KB and then writes the marker; a little room for it.
    static let maxOSLogBytes = 64 * 1024 + 256
    static let maxHangsBytes = 16 * 1024
    static let maxMemoryBytes = 1024
    /// GuestDiag.m's first line when `OSLogStore` can't be opened, followed by the reason.
    static let unavailablePrefix = "oslog unavailable: "
    static let truncationMarker = "[oslog truncated at 64 KB]"

    /// Logger entries, oldest first, one per line.
    public var logLines: [String]
    public var logCount: Int { logLines.count }
    /// The guest stopped writing entries at its cap.
    public var logTruncated: Bool
    /// Why the guest couldn't read its log store; nil when it could (or wrote no log file).
    public var logUnavailable: String?
    /// Whether the guest wrote a log file at all.
    public var hasLog: Bool
    public var hangs: [GuestHang]
    /// Peak `phys_footprint` over the one at launch; nil without a usable `memory.txt`.
    public var peakDeltaBytes: Int?

    public init(logLines: [String] = [], logTruncated: Bool = false, logUnavailable: String? = nil, hasLog: Bool = true,
                hangs: [GuestHang] = [], peakDeltaBytes: Int? = nil) {
        self.logLines = logLines; self.logTruncated = logTruncated; self.logUnavailable = logUnavailable
        self.hasLog = hasLog; self.hangs = hangs; self.peakDeltaBytes = peakDeltaBytes
    }

    public var longestHang: GuestHang? { hangs.max { $0.ms < $1.ms } }

    /// Reads the three files from a capture folder made by `GuestCaptureLocation.directory`; nil when none is usable.
    public static func read(captureDirectory: URL) -> GuestDiagnostics? {
        guard let location = GuestCaptureLocation.split(captureDirectory: captureDirectory) else { return nil }
        func file(_ name: String, _ limit: Int) -> Data? {
            ConfinedFile.read(under: location.container, path: location.path + [name], maxBytes: limit)
        }
        return parse(oslog: file(oslogFileName, maxOSLogBytes), hangs: file(hangsFileName, maxHangsBytes),
                     memory: file(memoryFileName, maxMemoryBytes))
    }

    /// Pure: the diagnostics in the three files' bytes, or nil when none of them holds anything usable.
    public static func parse(oslog: Data?, hangs: Data?, memory: Data?) -> GuestDiagnostics? {
        var diagnostics = GuestDiagnostics(hasLog: oslog != nil)
        if let oslog { parseLog(oslog, into: &diagnostics) }
        diagnostics.hangs = hangs.map(parseHangs) ?? []
        diagnostics.peakDeltaBytes = memory.flatMap(parseMemory)
        guard diagnostics.hasLog || !diagnostics.hangs.isEmpty || diagnostics.peakDeltaBytes != nil else { return nil }
        return diagnostics
    }

    private static func lines(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private static func parseLog(_ data: Data, into diagnostics: inout GuestDiagnostics) {
        var entries = lines(data)
        if let first = entries.first, first.hasPrefix(unavailablePrefix) {
            diagnostics.logUnavailable = String(first.dropFirst(unavailablePrefix.count))
            entries.removeFirst()
        }
        if entries.last == truncationMarker {
            diagnostics.logTruncated = true
            entries.removeLast()
        }
        diagnostics.logLines = entries
    }

    private static func parseHangs(_ data: Data) -> [GuestHang] {
        var hangs: [GuestHang] = []
        var current: GuestHang?
        for line in lines(data) {
            let words = line.split(separator: " ")
            if words.first == "hang" {
                if let current { hangs.append(current) }
                current = nil
                guard (2...3).contains(words.count), let ms = Int(words[1]), ms >= 0,
                      words.count == 2 || words[2] == "ongoing" else { continue }
                current = GuestHang(ms: ms, isOngoing: words.count == 3)
            } else {
                current?.frames.append(line)
            }
        }
        if let current { hangs.append(current) }
        return hangs
    }

    private static func parseMemory(_ data: Data) -> Int? {
        var values: [String: Int] = [:]
        for line in lines(data) {
            let words = line.split(separator: " ")
            guard words.count == 2, let value = Int(words[1]), value >= 0 else { return nil }
            values[String(words[0])] = value
        }
        guard let baseline = values["baseline"], let peak = values["peak"], peak >= baseline else { return nil }
        return peak - baseline
    }
}

extension AgentAppRunResultText {
    /// The most Logger entries and bytes the run result shows.
    public static let logsMaxLines = 40
    public static let logsMaxBytes = 2048
    /// The most frames shown for the longest hang.
    public static let hangMaxFrames = 8

    /// `Logs:` with the newest entries, then the hangs and the memory peak.
    public static func logsSection(_ diagnostics: GuestDiagnostics) -> String {
        var lines: [String] = []
        if let reason = diagnostics.logUnavailable {
            lines.append("Logs: Logger unavailable (\(reason))")
        } else if diagnostics.logLines.isEmpty && !diagnostics.logTruncated {
            // The guest writes oslog.txt only once there is an entry; its other files mean it was listening.
            lines.append("Logs: 0 entries")
        } else {
            let shown = logTail(diagnostics.logLines)
            let count = "\(diagnostics.logCount)\(diagnostics.logTruncated ? "+" : "")"
            let cut = diagnostics.logTruncated ? ", the log was cut at 64 KB" : ""
            lines.append("Logs: \(count) entries (showing \(shown.count)\(cut))")
            lines.append(contentsOf: shown)
        }
        if let longest = diagnostics.longestHang {
            let seconds = String(format: "%.1f", Double(longest.ms) / 1000)
            lines.append("hangs: \(diagnostics.hangs.count), longest \(seconds) s\(longest.isOngoing ? " (still hung when read)" : "")")
            lines.append(contentsOf: longest.frames.prefix(hangMaxFrames))
        }
        if let delta = diagnostics.peakDeltaBytes {
            lines.append("memory: peak +\(Int((Double(delta) / 1_048_576).rounded())) MB over launch")
        }
        return lines.joined(separator: "\n")
    }

    /// The newest entries that fit 40 lines and 2 KB, whole lines only, oldest first.
    private static func logTail(_ entries: [String]) -> [String] {
        var kept: [String] = []
        var bytes = 0
        for line in entries.reversed() {
            let cost = line.utf8.count + (kept.isEmpty ? 0 : 1)
            guard kept.count < logsMaxLines, bytes + cost <= logsMaxBytes else { break }
            kept.append(line)
            bytes += cost
        }
        return kept.reversed()
    }
}
