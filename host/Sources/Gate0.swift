import Darwin
import EditRunKit
import Foundation
import os

/// One line of gate0.jsonl: everything measured for a single compile+link.
struct Gate0Record: Codable, Sendable {
    let index: Int
    let frontendRC: Int32
    let frontendMs: Double
    let frontendPeakBytes: UInt64
    let linkRC: Int32?
    let linkMs: Double?
    let linkPeakBytes: UInt64?
    let canRunAgain: Bool
    let outSHA256: String?
    let objectSHA256: String?
    let footprintAfterBytes: UInt64
    let availableBytes: UInt64
    let runDirectory: String

    var verdictRun: Gate0Run {
        Gate0Run(index: index, frontendRC: frontendRC, linkRC: linkRC ?? -1, canRunAgain: canRunAgain,
                 outHash: outSHA256, footprintAfter: footprintAfterBytes)
    }
}

struct Gate0Report: Codable, Sendable {
    let target: String
    let requestedRuns: Int
    let pass: Bool
    let reasons: [String]
    /// Set when out hashes differ: says whether out.o differed too (frontend vs linker nondeterminism).
    let nondeterminismNote: String?
    let device: String
    let osVersion: String
    let runs: [Gate0Record]
}

/// Gate 0: does repeated compile+link in ONE process keep working? Runs the `macros` sample
/// N times (run 1 cold module cache, the rest warm), logging each run to an fsynced jsonl so a
/// crash leaves evidence, then writes gate0.json + DONE.
struct Gate0: Sendable {
    static let sample = RunConfig.Sample.macros
    static let defaultRuns = 10
    static let directoryPrefix = "gate0-"
    static let jsonlName = "gate0.jsonl"

    let runner: Runner
    let target: RunConfig.Target
    let count: Int

    /// `-gate0 <N=10> [-target ios|sim]`; nil without -gate0.
    static func fromLaunchArguments(_ args: [String], runner: Runner) -> Gate0? {
        guard let i = args.firstIndex(of: "-gate0") else { return nil }
        let count = args.indices.contains(i + 1) ? Int(args[i + 1]) : nil
        let target = args.firstIndex(of: "-target").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
            .flatMap(RunConfig.Target.init(rawValue:)) ?? .ios
        return Gate0(runner: runner, target: target, count: max(1, count ?? defaultRuns))
    }

    /// Blocking; call from a detached thread.
    func run(log: @Sendable (String) -> Void) -> Gate0Report {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let runs = runner.documents.appendingPathComponent("runs")
        let dir = runs.appendingPathComponent("\(Self.directoryPrefix)\(stamp)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let jsonl = JSONLWriter(url: dir.appendingPathComponent(Self.jsonlName))

        // Run 1 is cold by construction; every run (1 included) then uses the warm cache path.
        try? fm.removeItem(at: runner.moduleCache(for: target))
        let config = RunConfig(sample: Self.sample, target: target, cache: .warm, bundleIdMode: .fixed)

        var records: [Gate0Record] = []
        for index in 1...count {
            let result = runner.run(config, buildNumber: 0,
                                    runDirectory: runs.appendingPathComponent("g0run-\(stamp)-\(String(format: "%02d", index))"),
                                    package: false) { _ in }
            let record = Self.record(index: index, from: result)
            records.append(record)
            jsonl.append(record)
            log(Self.logLine(record, of: count, baseline: records.first { $0.index == 2 }))
            if !record.verdictRun.canRunAgain || record.frontendRC != 0 || (record.linkRC ?? -1) != 0 { break }
        }

        let verdict = Gate0Verdict.evaluate(records.map(\.verdictRun), expected: count)
        let report = Gate0Report(target: target.rawValue, requestedRuns: count, pass: verdict.pass, reasons: verdict.reasons,
                                 nondeterminismNote: Self.nondeterminismNote(records),
                                 device: Self.deviceModel(), osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                                 runs: records)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) { try? data.write(to: dir.appendingPathComponent("gate0.json"), options: .atomic) }
        log(verdict.pass ? "GATE0 PASS" : "GATE0 FAIL: \(verdict.reasons.joined(separator: "; "))")
        if let note = report.nondeterminismNote { log("gate0 note: \(note)") }
        fm.createFile(atPath: dir.appendingPathComponent("DONE").path, contents: Data())
        return report
    }

    /// Crash evidence: a gate0 directory with a jsonl but no DONE means the process died mid-gate.
    static func incompleteRunMessages(documents: URL) -> [String] {
        let runs = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: runs.path)) ?? []
        return names.filter { $0.hasPrefix(directoryPrefix) }.sorted().compactMap { name in
            let dir = runs.appendingPathComponent(name)
            guard fm.fileExists(atPath: dir.appendingPathComponent(jsonlName).path),
                  !fm.fileExists(atPath: dir.appendingPathComponent("DONE").path) else { return nil }
            let text = (try? String(contentsOf: dir.appendingPathComponent(jsonlName), encoding: .utf8)) ?? ""
            let done = text.split(separator: "\n").count
            return "gate0 incomplete (\(name)): last completed run \(done)/?"
        }
    }

    // MARK: pure helpers

    static func record(index: Int, from r: RunResult) -> Gate0Record {
        let fe = r.stages.first { $0.name == "frontend" }
        let ld = r.stages.first { $0.name == "link" }
        return Gate0Record(index: index, frontendRC: fe?.exitCode ?? -1, frontendMs: fe?.milliseconds ?? 0,
                           frontendPeakBytes: fe?.peakFootprintBytes ?? 0, linkRC: ld?.exitCode,
                           linkMs: ld?.milliseconds, linkPeakBytes: ld?.peakFootprintBytes,
                           canRunAgain: r.linkCanRunAgain, outSHA256: r.outSHA256, objectSHA256: r.objectSHA256,
                           footprintAfterBytes: r.footprintAfterBytes, availableBytes: Memory.available(),
                           runDirectory: r.runDirectory)
    }

    static func logLine(_ r: Gate0Record, of count: Int, baseline: Gate0Record?) -> String {
        let mb = { (b: UInt64) in b >> 20 }
        let delta = baseline.map { Int64(r.footprintAfterBytes >> 20) - Int64($0.footprintAfterBytes >> 20) }
        let deltaText = (r.index >= 2 ? delta : nil).map { String(format: "%+lld", $0) + "MB" } ?? "-"
        return "gate0 \(r.index)/\(count) fe rc=\(r.frontendRC) \(Int(r.frontendMs))ms pk=\(mb(r.frontendPeakBytes))MB | "
            + "ld rc=\(r.linkRC.map(String.init) ?? "-") \(Int(r.linkMs ?? 0))ms pk=\(mb(r.linkPeakBytes ?? 0))MB canRunAgain=\(r.canRunAgain ? 1 : 0) | "
            + "out=\(r.outSHA256.map { String($0.prefix(4)) } ?? "-")… o=\(r.objectSHA256.map { String($0.prefix(4)) } ?? "-")… | "
            + "fp=\(mb(r.footprintAfterBytes))MB Δrun2=\(deltaText) avail=\(mb(r.availableBytes))MB"
    }

    static func nondeterminismNote(_ records: [Gate0Record]) -> String? {
        guard let first = records.first, let differing = records.first(where: { $0.outSHA256 != first.outSHA256 }) else { return nil }
        let objectsEqual = records.allSatisfy { $0.objectSHA256 == first.objectSHA256 }
        return "out differs at run \(differing.index): out.o \(objectsEqual ? "identical across runs (linker-side)" : "also differs (frontend-side)")"
    }

    static func deviceModel() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return "simulator:\(sim)" }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }
}

/// Appends one JSON object per line and fsyncs, so the last completed run survives a crash.
private final class JSONLWriter: @unchecked Sendable {
    private let url: URL
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    init(url: URL) {
        self.url = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }

    func append<T: Encodable>(_ value: T) {
        guard let data = try? encoder.encode(value), let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data("\n".utf8))
        try? handle.synchronize()
    }
}
