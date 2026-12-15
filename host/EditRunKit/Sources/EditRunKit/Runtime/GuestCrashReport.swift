import Foundation

/// Where the guest writes its capture files, relative to its data container. The host and the stub runtime both use it.
public enum GuestCaptureLocation {
    public static let logFileName = "output.log"
    public static let crashFileName = "crash.txt"
    /// The most launches whose capture folders are kept in a container.
    public static let keptLaunches = 5

    public static func root(container: URL) -> URL {
        container.appendingPathComponent("Library/Logs/Appwright", isDirectory: true)
    }

    public static func directory(container: URL, runId: String) -> URL {
        root(container: container).appendingPathComponent(runId, isDirectory: true)
    }

    /// The trusted container and the path below it (`Library/Logs/Appwright/<runId>`) of a capture directory made by
    /// `directory(container:runId:)`; nil for any other URL. The host reads the guest's files from the container
    /// down, so a link the guest plants below it can't lead the read elsewhere.
    public static func split(captureDirectory: URL) -> (container: URL, path: [String])? {
        let suffix = ["Library", "Logs", "Appwright"]
        let parts = captureDirectory.standardizedFileURL.pathComponents
        guard parts.count > suffix.count + 2, Array(parts[(parts.count - suffix.count - 1)..<(parts.count - 1)]) == suffix,
              let runId = parts.last, !runId.isEmpty else { return nil }
        var container = captureDirectory.standardizedFileURL
        for _ in 0...suffix.count { container.deleteLastPathComponent() }
        return (container, suffix + [runId])
    }

    /// A guest's data container under the install root (`<root>/Data/Application/<dataUUID>`).
    public static func container(installRoot: URL, dataUUID: String) -> URL {
        installRoot.appendingPathComponent("Data/Application/\(dataUUID)", isDirectory: true)
    }

    /// Removes every launch folder under the container's capture root except the newest `keep`. Best effort.
    public static func prune(container: URL, keeping keep: Int = keptLaunches, fileManager: FileManager = .default) {
        let root = root(container: container)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { return }
        let folders = entries.compactMap { url -> (URL, Date)? in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            guard values?.isDirectory == true else { return nil }
            return (url, values?.contentModificationDate ?? .distantPast)
        }
        for (url, _) in folders.sorted(by: { $0.1 > $1.1 }).dropFirst(max(0, keep)) {
            try? fileManager.removeItem(at: url)
        }
    }
}

/// What the host knows about how a guest died. `kind == .unknown` means only the log survived.
public struct GuestCrashReport: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case signal, exception, unknown }

    public static let maxFrames = 64
    public static let summaryFrames = 15

    public var kind: Kind
    /// Signal number for `.signal`, else nil.
    public var signal: Int32?
    /// `SIGSEGV`, or the exception's class name.
    public var name: String
    public var reason: String
    public var faultAddress: String?
    public var frames: [String]
    public var logTail: String
    public var logTruncated: Bool

    public init(kind: Kind, signal: Int32? = nil, name: String = "", reason: String = "", faultAddress: String? = nil,
                frames: [String] = [], logTail: String = "", logTruncated: Bool = false) {
        self.kind = kind
        self.signal = signal
        self.name = name
        self.reason = reason
        self.faultAddress = faultAddress
        self.frames = frames
        self.logTail = logTail
        self.logTruncated = logTruncated
    }

    /// What `result.json` keeps: the cause and the top frames, not the log (that is `guest-output.txt`).
    public var summary: GuestCrashSummary {
        GuestCrashSummary(kind: kind, signal: signal, name: name, reason: reason, faultAddress: faultAddress,
                          frames: Array(frames.prefix(Self.summaryFrames)))
    }
}

/// The crash as stored in the run record's `launch.crash`.
public struct GuestCrashSummary: Codable, Equatable, Sendable {
    public var kind: GuestCrashReport.Kind
    public var signal: Int32?
    public var name: String
    public var reason: String
    public var faultAddress: String?
    public var frames: [String]

    public init(kind: GuestCrashReport.Kind, signal: Int32? = nil, name: String = "", reason: String = "",
                faultAddress: String? = nil, frames: [String] = []) {
        self.kind = kind
        self.signal = signal
        self.name = name
        self.reason = reason
        self.faultAddress = faultAddress
        self.frames = frames
    }

    /// One line for the crash notice: "SIGSEGV at 0x0", "Fatal error: … (SIGTRAP)" or "NSException: reason".
    public var reasonLine: String {
        switch kind {
        case .signal:
            guard !reason.isEmpty else {
                return faultAddress.map { "\(name) at \($0)" } ?? name
            }
            return "\(reason) (\(name))"
        case .exception:
            return reason.isEmpty ? name : "\(name): \(reason)"
        case .unknown:
            return reason
        }
    }
}

/// Parses the guest's `crash.txt` and `output.log`. Never throws: whatever is missing or corrupt is left out.
public enum GuestCrashParser {
    private static let recordHeader = "osw-crash 1"
    private static let truncationMarker = "[output truncated at 1 MB]"
    private static let trapSignals: Set<Int32> = [SIGTRAP, SIGILL]
    private static let swiftTrapPrefixes = ["Fatal error:", "Precondition failed"]

    /// nil when there is nothing to report (neither file has content).
    public static func parse(crash: Data?, log: Data?) -> GuestCrashReport? {
        let logText = log.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let records = crash.map { parseRecords(String(decoding: $0, as: UTF8.self)) } ?? []
        let tail = GuestLogTail.tail(log ?? Data())
        let truncated = logText.contains(truncationMarker)

        // An exception record wins: LC aborts afterwards, which adds a SIGABRT record that only repeats it.
        guard let chosen = records.first(where: { $0.kind == .exception }) ?? records.first else {
            guard !logText.isEmpty else { return nil }
            return GuestCrashReport(kind: .unknown, reason: swiftTrapReason(in: logText) ?? "",
                                    logTail: tail, logTruncated: truncated)
        }
        var report = chosen
        if report.kind == .signal, let signal = report.signal, trapSignals.contains(signal), report.reason.isEmpty {
            report.reason = swiftTrapReason(in: logText) ?? ""
        }
        report.logTail = tail
        report.logTruncated = truncated
        return report
    }

    /// The last `Fatal error:` or `Precondition failed` line: how a Swift trap says why.
    static func swiftTrapReason(in log: String) -> String? {
        log.split(separator: "\n", omittingEmptySubsequences: true).reversed().first { line in
            swiftTrapPrefixes.contains { line.contains($0) }
        }.map { line in
            let text = String(line)
            let start = swiftTrapPrefixes.compactMap { text.range(of: $0)?.lowerBound }.min() ?? text.startIndex
            return String(text[start...]).trimmingCharacters(in: .whitespaces)
        }
    }

    private static func parseRecords(_ text: String) -> [GuestCrashReport] {
        var records: [GuestCrashReport] = []
        var current: GuestCrashReport?
        var inFrames = false
        func flush() {
            if let record = current, record.kind != .unknown { records.append(record) }
            current = nil
            inFrames = false
        }
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line == recordHeader {
                flush()
                current = GuestCrashReport(kind: .unknown)
                continue
            }
            guard current != nil else { continue }
            if inFrames {
                if line == "end" { flush(); continue }
                if !line.isEmpty, current!.frames.count < GuestCrashReport.maxFrames {
                    current!.frames.append(line.trimmingCharacters(in: .whitespaces))
                }
                continue
            }
            apply(line, to: &current!, inFrames: &inFrames)
        }
        flush()
        return records
    }

    private static func apply(_ line: String, to record: inout GuestCrashReport, inFrames: inout Bool) {
        let (key, value) = split(line)
        switch key {
        case "kind":
            record.kind = GuestCrashReport.Kind(rawValue: value) ?? .unknown
        case "signal":
            let parts = value.split(separator: " ")
            if let number = parts.first.flatMap({ Int32($0) }) { record.signal = number }
            if parts.count > 1 { record.name = String(parts[1]) }
        case "addr": record.faultAddress = value
        case "name": record.name = unescape(value)
        case "reason": record.reason = unescape(value)
        case "frames": inFrames = true
        default: break
        }
    }

    private static func split(_ line: String) -> (String, String) {
        guard let space = line.firstIndex(of: " ") else { return (line, "") }
        return (String(line[..<space]), String(line[line.index(after: space)...]))
    }

    /// Undoes the capture's escapes in one pass (`\\\\`, `\\n`, `\\r`); any other backslash stays as it is.
    private static func unescape(_ value: String) -> String {
        var out = ""
        var pending = false
        for character in value.unicodeScalars {
            guard pending else {
                if character == "\\" { pending = true } else { out.unicodeScalars.append(character) }
                continue
            }
            pending = false
            switch character {
            case "\\": out.append("\\")
            case "n": out.append("\n")
            case "r": out.append("\r")
            default: out.append("\\"); out.unicodeScalars.append(character)
            }
        }
        if pending { out.append("\\") }
        return out
    }
}

/// The end of a log, small enough for a prompt and a notice.
public enum GuestLogTail {
    public static let maxLines = 40
    public static let maxBytes = 4096

    /// The last 40 lines or 4 KB, whichever is smaller, never starting inside a UTF-8 character.
    public static func tail(_ data: Data) -> String {
        var bytes = data.suffix(maxBytes)
        while let first = bytes.first, first & 0b1100_0000 == 0b1000_0000 { bytes = bytes.dropFirst() }
        let text = String(decoding: bytes, as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        return lines.suffix(maxLines).joined(separator: "\n")
    }
}

/// How a crash reads to the user: the notice line and the text the Copy button puts on the pasteboard.
public enum GuestCrashPresentation {
    public static let noOutput = "No output captured"

    public static func copyText(_ report: GuestCrashReport) -> String {
        var sections = ["Crash: \(report.summary.reasonLine)"]
        if report.kind == .signal, let address = report.faultAddress { sections.append("Fault address: \(address)") }
        if !report.frames.isEmpty { sections.append("Frames:\n" + report.frames.joined(separator: "\n")) }
        let log = report.logTail.isEmpty ? noOutput : report.logTail
        sections.append("Log (last lines):\n" + log + (report.logTruncated ? "\n[output truncated at 1 MB]" : ""))
        return sections.joined(separator: "\n\n")
    }
}
