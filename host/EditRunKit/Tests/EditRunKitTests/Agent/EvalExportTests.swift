import Testing
import Foundation
@testable import EditRunKit

@Suite struct EvalExportTests {
    private let fm = FileManager.default

    private func temp() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("EvalExport-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func result(_ index: Int, folder: String?, shot: String? = nil, skipped: Bool = false) -> EvalResult {
        skipped ? .skipped(promptIndex: index, repetition: 0, prompt: "p\(index)")
            : EvalResult(promptIndex: index, prompt: "p\(index)", compiled: true, buildAttempts: 1, turns: 1,
                         usage: TokenUsage(), costUSD: 1, seconds: 1, runFolder: folder, launch: .running, screenshot: shot)
    }

    private func files(under root: URL) -> [String] {
        ((try? fm.subpathsOfDirectory(atPath: root.path)) ?? []).filter {
            (try? root.appendingPathComponent($0).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted()
    }

    @Test func stagesTheEvalJSONAndEachRunsAgentJSONAndFinalShot() throws {
        let runs = try temp(), staging = try temp()
        defer { try? fm.removeItem(at: runs); try? fm.removeItem(at: staging) }
        try write("a", to: runs.appendingPathComponent("r0/agent.json"))
        try write("s", to: runs.appendingPathComponent("r0/app-run-1/shot.jpg"))
        try write("noise", to: runs.appendingPathComponent("r0/log.txt"))
        try write("b", to: runs.appendingPathComponent("r1/agent.json"))   // this run has no screenshot
        let record = EvalRecord(model: "m", status: .completed, promptCount: 3, results: [
            result(0, folder: "r0", shot: "r0/app-run-1/shot.jpg"), result(1, folder: "r1"), result(2, folder: nil, skipped: true)])

        try EvalExport.stage(record: record, runsRoot: runs, into: staging)

        #expect(files(under: staging) == ["eval.json", "runs/r0/agent.json", "runs/r0/app-run-1/shot.jpg", "runs/r1/agent.json"])
        let decoded = try EvalRecord.decode(Data(contentsOf: staging.appendingPathComponent("eval.json")))
        #expect(decoded == record)
    }

    @Test func aMissingFileIsSkippedNotThrown() throws {
        let runs = try temp(), staging = try temp()
        defer { try? fm.removeItem(at: runs); try? fm.removeItem(at: staging) }
        let record = EvalRecord(model: "m", status: .completed, promptCount: 1, results: [
            result(0, folder: "gone", shot: "gone/app-run-1/shot.jpg")])
        try EvalExport.stage(record: record, runsRoot: runs, into: staging)
        #expect(files(under: staging) == ["eval.json"])
    }

    @Test(arguments: ["../secret.txt", "r0/../../secret.txt", "/etc/hosts", "r0//shot.jpg", ""])
    func aScreenshotPathThatLeavesTheRunsFolderIsRejected(path: String) throws {
        let runs = try temp(), staging = try temp()
        defer { try? fm.removeItem(at: runs); try? fm.removeItem(at: staging) }
        try write("secret", to: runs.deletingLastPathComponent().appendingPathComponent("secret.txt"))
        let record = EvalRecord(model: "m", status: .completed, promptCount: 1, results: [result(0, folder: "r0", shot: path)])
        #expect(throws: EvalExport.ExportError.self) { try EvalExport.stage(record: record, runsRoot: runs, into: staging) }
        #expect(!files(under: staging).contains { $0.hasSuffix("secret.txt") })
    }

    @Test(arguments: ["..", "a/b", "/abs"])
    func aRunFolderThatIsNotOnePlainNameIsRejected(folder: String) throws {
        let runs = try temp(), staging = try temp()
        defer { try? fm.removeItem(at: runs); try? fm.removeItem(at: staging) }
        let record = EvalRecord(model: "m", status: .completed, promptCount: 1, results: [result(0, folder: folder)])
        #expect(throws: EvalExport.ExportError.self) { try EvalExport.stage(record: record, runsRoot: runs, into: staging) }
    }

    @Test func aSymlinkInsideARunIsNotFollowed() throws {
        let runs = try temp(), staging = try temp()
        defer { try? fm.removeItem(at: runs); try? fm.removeItem(at: staging) }
        let outside = runs.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).txt")
        try write("secret", to: outside)
        defer { try? fm.removeItem(at: outside) }
        try fm.createDirectory(at: runs.appendingPathComponent("r0"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: runs.appendingPathComponent("r0/agent.json"), withDestinationURL: outside)
        let record = EvalRecord(model: "m", status: .completed, promptCount: 1, results: [result(0, folder: "r0")])
        try EvalExport.stage(record: record, runsRoot: runs, into: staging)
        #expect(files(under: staging) == ["eval.json"])
    }
}
