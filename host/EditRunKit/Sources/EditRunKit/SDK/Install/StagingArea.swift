import Foundation

/// Written into an installed SDK; the locator reads it to report what is installed.
struct SDKManifest: Codable, Equatable, Sendable {
    let sdkName: String
    let sdkVersion: String
    let indexSHA256: String
    let files: Int
    let installedBytes: Int
}

/// `Application Support/SDK/`: the SDK downloads into `.staging-<name>-<ver>/` with a journal
/// of verified files, then `commit` swaps it in as `<name>-<ver>/` atomically.
struct StagingArea: Sendable {
    static let journalName = ".install-journal.json"
    static let manifestName = ".sdk-manifest.json"
    static let trashPrefix = ".trash-"

    let sdkRoot: URL
    let sdkName: String
    let sdkVersion: String
    let fileSystem: any SDKFileSystem

    var stagingURL: URL { sdkRoot.appendingPathComponent(".staging-\(sdkName)-\(sdkVersion)") }
    var installURL: URL { sdkRoot.appendingPathComponent("\(sdkName)-\(sdkVersion)") }
    private var journalURL: URL { stagingURL.appendingPathComponent(Self.journalName) }

    /// Creates the staging dir if needed (keeping what an earlier attempt wrote) and returns it.
    func prepare() throws -> URL {
        try fileSystem.createDirectory(stagingURL)
        return stagingURL
    }

    /// The journal from an earlier attempt; empty when there is none or it can't be read.
    func loadJournal() throws -> InstallJournal {
        guard fileSystem.fileExists(journalURL), let data = try? fileSystem.read(journalURL) else { return InstallJournal() }
        return (try? JSONDecoder().decode(InstallJournal.self, from: data)) ?? InstallJournal()
    }

    func saveJournal(_ journal: InstallJournal) throws {
        try fileSystem.write(JSONEncoder().encode(journal), to: journalURL)
    }

    /// Writes the manifest, then swaps staging in. An existing SDK is exchanged atomically and
    /// moved to a trash dir; if anything fails, the old SDK stays where it was.
    func commit(_ manifest: SDKManifest) throws {
        try fileSystem.write(JSONEncoder().encode(manifest), to: stagingURL.appendingPathComponent(Self.manifestName))
        if fileSystem.fileExists(installURL) {
            try fileSystem.swapItems(stagingURL, installURL)
            try fileSystem.moveItem(stagingURL, to: sdkRoot.appendingPathComponent(Self.trashPrefix + UUID().uuidString))
        } else {
            try fileSystem.moveItem(stagingURL, to: installURL)
        }
        try fileSystem.removeItem(installURL.appendingPathComponent(Self.journalName))
    }

    func installedManifest() throws -> SDKManifest? {
        let url = installURL.appendingPathComponent(Self.manifestName)
        guard fileSystem.fileExists(url) else { return nil }
        return try JSONDecoder().decode(SDKManifest.self, from: fileSystem.read(url))
    }

    /// Renames the installed SDK into a trash dir in one step, so a build reading it keeps its
    /// files until `emptyTrash`. Nothing to do when none is installed.
    func trashInstalled() throws {
        guard fileSystem.fileExists(installURL) else { return }
        try fileSystem.moveItem(installURL, to: sdkRoot.appendingPathComponent(Self.trashPrefix + UUID().uuidString))
    }

    /// Removes replaced SDKs. Call it when no build is reading the old one.
    func emptyTrash() throws {
        for url in try fileSystem.contentsOfDirectory(sdkRoot) where url.lastPathComponent.hasPrefix(Self.trashPrefix) {
            try fileSystem.removeItem(url)
        }
    }

    /// Cancels: deletes the staging dir and its journal.
    func discard() throws { try fileSystem.removeItem(stagingURL) }
}
