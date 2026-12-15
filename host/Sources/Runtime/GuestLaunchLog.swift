import EditRunKit
import Foundation

/// Where a launch is written: `launch:` lines in the run's `log.txt` and a `launch` object in its
/// `result.json`. Everything is scrubbed of certificate material first.
struct GuestLaunchLog {
    let runDirectory: URL
    let redactor: CertificateRedactor

    /// Creates the run folder up front: a home launch has no build to have made it, and the lines logged before the
    /// record exists (preflight, resolve, sign) are the diagnostics a failed launch leaves behind.
    init(runDirectory: URL, redactor: CertificateRedactor) {
        self.runDirectory = runDirectory
        self.redactor = redactor
        try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
    }

    private var logURL: URL { runDirectory.appendingPathComponent("log.txt") }
    private var resultURL: URL { runDirectory.appendingPathComponent("result.json") }

    func line(_ message: String) {
        let stamp = Self.formatter.string(from: Date())
        let text = "[\(stamp)] launch: \(redactor.redact(message))\n"
        guard let handle = try? FileHandle(forWritingTo: logURL) else {
            try? Data(text.utf8).write(to: logURL)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }

    /// Replaces `launch` in result.json, keeping every other key. An unreadable result.json is left alone.
    func write(_ record: GuestLaunchRecord) {
        var object: [String: Any] = [:]
        if let existing = try? Data(contentsOf: resultURL) {
            guard let parsed = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any] else {
                return line("result.json unreadable, launch record not saved")
            }
            object = parsed
        }
        guard let data = try? record.jsonData(), let launch = try? JSONSerialization.jsonObject(with: data) else { return }
        object["launch"] = launch
        guard let out = try? JSONSerialization.data(withJSONObject: object,
                                                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return }
        try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        try? out.write(to: resultURL, options: .atomic)
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}
