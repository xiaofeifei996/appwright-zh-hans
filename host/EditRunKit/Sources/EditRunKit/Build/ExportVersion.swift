import Foundation

/// `CFBundleVersion` for an exported app: `N.M`, N the build counter baked into the installed app and M a per-project
/// export counter, so re-exporting an unchanged build is still newer than the last export and a fresh build always
/// outranks every export of the one before. iOS allows up to three dot-separated integers.
public enum ExportVersion {
    public static func bundleVersion(buildNumber: Int, exportSequence: Int) -> String {
        "\(buildNumber).\(exportSequence)"
    }
}

extension ProjectStore {
    public static let exportSequenceName = "export-sequence.json"

    private struct ExportSequence: Codable { let last: Int }

    /// Returns 1, 2, 3, … per project, persisted in the project folder so it goes away with the project. An unreadable
    /// file restarts the count: the build number in front still moves forward with every build.
    public func nextExportSequence(_ id: UUID) throws -> Int {
        try Self.nextExportSequence(in: directory(id))
    }

    /// The same, from a project folder URL, so it can run off the main actor without the store.
    public static func nextExportSequence(in projectDirectory: URL) throws -> Int {
        let url = projectDirectory.appendingPathComponent(exportSequenceName)
        let previous = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ExportSequence.self, from: $0) }?.last ?? 0
        let next = previous + 1
        try JSONEncoder().encode(ExportSequence(last: next)).write(to: url, options: .atomic)
        return next
    }
}
