import Foundation

/// The permission-gated capabilities the framework probe guest exercises.
public enum FrameworkProbeStepName: String, Codable, CaseIterable, Sendable {
    case camera, microphone, photos, location, speech
}

/// What one probe step shows about a permission, in the order of how likely each cause is.
public enum FrameworkProbeVerdict: String, Codable, Sendable {
    case works
    /// A prompt appeared and the answer was no.
    case deniedAfterPrompt
    /// Not authorized and no prompt appeared: an extension point TCC never prompts for.
    case deniedNoPrompt
    /// Authorized, but the capture itself produced nothing.
    case promptedNoCapture
    case notRun
}

public struct FrameworkProbeStep: Codable, Equatable, Sendable {
    public var name: FrameworkProbeStepName
    public var statusBefore: String
    /// nil when the status was already decided before the request, so no prompt was expected.
    public var prompted: Bool?
    public var authorization: String
    public var works: Bool?
    public var detail: String
    public var elapsedMs: Int

    public init(name: FrameworkProbeStepName, statusBefore: String, prompted: Bool?, authorization: String,
                works: Bool?, detail: String, elapsedMs: Int) {
        self.name = name
        self.statusBefore = statusBefore
        self.prompted = prompted
        self.authorization = authorization
        self.works = works
        self.detail = detail
        self.elapsedMs = elapsedMs
    }

    /// The guest names the step under "step" on the wire.
    private enum CodingKeys: String, CodingKey {
        case name = "step", statusBefore, prompted, authorization, works, detail, elapsedMs
    }

    private static let granted: Set<String> = ["authorized", "authorizedWhenInUse", "authorizedAlways", "limited"]

    public var verdict: FrameworkProbeVerdict {
        if works == true { return .works }
        if Self.granted.contains(authorization) { return .promptedNoCapture }
        return prompted == true ? .deniedAfterPrompt : .deniedNoPrompt
    }
}

public struct FrameworkProbeRecord: Codable, Equatable, Sendable {
    public var schema: Int
    public var startedAt: Date
    public var osVersion: String
    public var deviceModel: String
    public var buildSeconds: Double?
    /// True when the guest build ran with an empty module cache (the slow first import of AVFoundation and friends).
    public var coldModuleCache: Bool
    public var buildFailed: Bool
    public var steps: [FrameworkProbeStep]
    public var finished: Bool

    public static let currentSchema = 1

    public init(startedAt: Date, osVersion: String, deviceModel: String, buildSeconds: Double?, coldModuleCache: Bool,
                buildFailed: Bool, steps: [FrameworkProbeStep], finished: Bool) {
        self.schema = Self.currentSchema
        self.startedAt = startedAt
        self.osVersion = osVersion
        self.deviceModel = deviceModel
        self.buildSeconds = buildSeconds
        self.coldModuleCache = coldModuleCache
        self.buildFailed = buildFailed
        self.steps = steps
        self.finished = finished
    }

    public func verdict(of name: FrameworkProbeStepName) -> FrameworkProbeVerdict {
        steps.first { $0.name == name }?.verdict ?? .notRun
    }
}

/// The probe guest reports over stdout: one JSON object per line after `prefix`, ending with `{"done":true}`.
public enum FrameworkProbeLog {
    public static let prefix = "OSWPROBE "

    /// The lines that start with `prefix`. Splits on "\n" only (a trailing "\r" is JSON whitespace): U+2028 and its kin can sit
    /// unescaped inside a string value, and `Character.isNewline` would cut the record there.
    static func taggedLines(in log: String) -> [String] {
        log.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { $0.hasPrefix(prefix) }
    }

    private struct Done: Decodable { var done: Bool }

    /// Reads the tagged lines of a guest's output log. Ignores everything else, skips malformed or truncated
    /// lines (the capture is capped and the guest can die mid-write), and keeps the last entry of a repeated step.
    public static func parse(_ log: String) -> (steps: [FrameworkProbeStep], finished: Bool) {
        var steps: [FrameworkProbeStep] = []
        var finished = false
        let decoder = JSONDecoder()
        for line in taggedLines(in: log) {
            let data = Data(line.dropFirst(prefix.count).utf8)
            if let step = try? decoder.decode(FrameworkProbeStep.self, from: data) {
                if let index = steps.firstIndex(where: { $0.name == step.name }) { steps[index] = step } else { steps.append(step) }
            } else if (try? decoder.decode(Done.self, from: data))?.done == true {
                finished = true
            }
        }
        return (steps, finished)
    }
}

/// Turns a probe run's guest log into the files the runs export shares: `fwprobe.jsonl` (the raw tagged lines)
/// and `fwprobe.json` (the parsed record), inside a `<stamp>-fwprobe` run folder.
public enum FrameworkProbeCollector {
    public static let recordFileName = "fwprobe.json"
    public static let rawLinesFileName = "fwprobe.jsonl"

    public struct Header: Sendable {
        public var startedAt: Date
        public var osVersion: String
        public var deviceModel: String
        public var buildSeconds: Double?
        public var coldModuleCache: Bool
        public var buildFailed: Bool

        public init(startedAt: Date, osVersion: String, deviceModel: String, buildSeconds: Double?,
                    coldModuleCache: Bool, buildFailed: Bool) {
            self.startedAt = startedAt
            self.osVersion = osVersion
            self.deviceModel = deviceModel
            self.buildSeconds = buildSeconds
            self.coldModuleCache = coldModuleCache
            self.buildFailed = buildFailed
        }
    }

    /// `20231114T221320Z-fwprobe`: ISO 8601 without separators, like the other run folders.
    public static func runFolderName(at date: Date) -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
            .replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
        return stamp + "-fwprobe"
    }

    /// `log` is the guest's whole output, or nil when the guest never ran (a failed build).
    @discardableResult
    public static func collect(log: Data?, header: Header, into folder: URL,
                               fileManager: FileManager = .default) throws -> FrameworkProbeRecord {
        let text = log.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let parsed = FrameworkProbeLog.parse(text)
        let record = FrameworkProbeRecord(
            startedAt: header.startedAt, osVersion: header.osVersion, deviceModel: header.deviceModel,
            buildSeconds: header.buildSeconds, coldModuleCache: header.coldModuleCache, buildFailed: header.buildFailed,
            steps: parsed.steps, finished: parsed.finished)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let tagged = FrameworkProbeLog.taggedLines(in: text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        try Data((tagged.joined(separator: "\n") + (tagged.isEmpty ? "" : "\n")).utf8)
            .write(to: folder.appendingPathComponent(rawLinesFileName), options: .atomic)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: folder.appendingPathComponent(recordFileName), options: .atomic)
        return record
    }
}
