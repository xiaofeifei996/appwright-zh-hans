import EditRunKit
import Foundation

/// Files of one run under `Documents/runs/<ts>-agent-<module>/`. The record holds no key (see `AgentRunRecord`).
struct AgentRunRecorder {
    let folder: URL

    func append(_ line: AgentProgressLine) throws {
        let url = try prepared().appendingPathComponent(AgentRunFiles.progressName)
        let data = try line.jsonLine()
        guard FileManager.default.fileExists(atPath: url.path) else { return try data.write(to: url) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    func write(_ record: AgentRunRecord) throws {
        try record.encoded().write(to: prepared().appendingPathComponent(AgentRunFiles.recordName), options: .atomic)
    }

    private func prepared() throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
