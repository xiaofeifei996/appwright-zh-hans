import Foundation

/// Packs every `Documents/runs/*/{result.json,log.txt,agent.json,eval.json}` into one zip for sharing
/// off the device. Binaries (out, out.o) are left out to keep the archive small.
struct RunsExporter: Sendable {
    let runsDirectory: URL
    let temporaryDirectory: URL

    static let archiveName = "appwright-runs.zip"
    static let exportedFiles = ["result.json", "log.txt", "gate0.json", "gate0.jsonl", "agent.json", "eval.json",
                                     "bgspike.jsonl", "bgspike.json", "fwprobe.jsonl", "fwprobe.json"]

    enum ExportError: Error { case noRuns, zipFailed(String) }

    static func live(documents: URL) -> RunsExporter {
        RunsExporter(runsDirectory: documents.appendingPathComponent("runs"),
                     temporaryDirectory: FileManager.default.temporaryDirectory)
    }

    func makeArchive() throws -> URL {
        let fm = FileManager.default
        let staging = temporaryDirectory.appendingPathComponent("ondevice-swift-runs")
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        let runs = (try? fm.contentsOfDirectory(at: runsDirectory, includingPropertiesForKeys: nil)) ?? []
        var copied = 0
        for run in runs {
            let files = Self.exportedFiles.map { run.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
            guard !files.isEmpty else { continue }
            let dest = staging.appendingPathComponent(run.lastPathComponent)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            for file in files {
                try fm.copyItem(at: file, to: dest.appendingPathComponent(file.lastPathComponent))
                copied += 1
            }
        }
        guard copied > 0 else { throw ExportError.noRuns }
        return try Self.zip(staging, to: temporaryDirectory.appendingPathComponent(Self.archiveName))
    }

    /// NSFileCoordinator's `.forUploading` read hands back a zip of a directory;
    /// the zip only lives for the block, so copy it out.
    static func zip(_ directory: URL, to archive: URL) throws -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: archive)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading,
                                       error: &coordinationError) { zipped in
            do { try fm.copyItem(at: zipped, to: archive) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw ExportError.zipFailed(error.localizedDescription) }
        return archive
    }
}
