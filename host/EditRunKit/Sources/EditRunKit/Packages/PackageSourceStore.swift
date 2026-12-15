import Foundation

/// Extracted package sources, once per device: `<root>/<owner>/<repo>/<tag>/` with a `.complete` marker written last.
/// A directory without the marker is treated as absent and fetched again.
public struct PackageSourceStore: Sendable {
    public struct Entry: Equatable, Sendable {
        public let directory: URL
        /// The commit the archive was built from, when its header said so.
        public let commit: String?
    }

    static let marker = ".complete"

    public let root: URL
    private let limits: PackageLimits

    public init(root: URL, limits: PackageLimits = .standard) { self.root = root; self.limits = limits }

    /// The folder for `identity` at `tag`. The names come from callers that may hold hostile input (a hand-edited pin, a
    /// compromised API answer), so they must be plain path components (a release tag is `1.2.3` with an optional `v`) and
    /// the result must sit inside `root`; anything else throws before any disk or network work.
    public func directory(for identity: PackageIdentity, tag: PackageTag) throws -> URL {
        guard identity.isSafeName else { throw PackageSourceError.unsafeName(identity.id) }
        guard SemanticVersion(tag: tag.name) != nil else { throw PackageSourceError.unsafeName(tag.name) }
        let directory = root.appendingPathComponent(identity.owner).appendingPathComponent(identity.repo).appendingPathComponent(tag.name)
        let base = root.standardizedFileURL.path
        guard directory.standardizedFileURL.path.hasPrefix(base + "/") else { throw PackageSourceError.unsafeName(tag.name) }
        return directory
    }

    /// The extracted package at `tag` if it is on disk and complete; never touches the network.
    public func existingEntry(for identity: PackageIdentity, tag: PackageTag) -> Entry? {
        (try? directory(for: identity, tag: tag)).flatMap(existing)
    }

    /// The cached entry when complete, else downloads, extracts and marks it. A failure leaves nothing behind.
    public func ensure(_ identity: PackageIdentity, tag: PackageTag, from source: any PackageSource) async throws -> Entry {
        let directory = try self.directory(for: identity, tag: tag)
        if let entry = existing(directory) { return entry }

        let fm = FileManager.default
        let scratch = root.appendingPathComponent(".tmp")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let archive = scratch.appendingPathComponent("\(UUID().uuidString).tar.gz")
        defer { try? fm.removeItem(at: archive) }
        try await source.archive(of: identity, tag: tag, to: archive)
        try Task.checkCancellation()

        try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        let extraction = try PackageArchive.extract(archive: archive, to: directory, limits: limits)
        let note = Marker(commit: extraction.commit ?? tag.commit)
        do {
            try JSONEncoder().encode(note).write(to: directory.appendingPathComponent(Self.marker), options: .atomic)
        } catch {
            try? fm.removeItem(at: directory)
            throw PackageArchiveError.io(error.localizedDescription)
        }
        return Entry(directory: directory, commit: note.commit)
    }

    private func existing(_ directory: URL) -> Entry? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(Self.marker)),
              let note = try? JSONDecoder().decode(Marker.self, from: data) else { return nil }
        return Entry(directory: directory, commit: note.commit)
    }

    /// The manifest SwiftPM would read from an extracted package.
    public func manifest(in directory: URL) throws -> PackageManifest {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        guard let file = ManifestSelector.select(from: names) else { throw PackageManifestError.unreadable("no Package.swift") }
        guard let text = try? String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8) else {
            throw PackageManifestError.unreadable("Package.swift isn't text")
        }
        return try PackageManifest.parse(text)
    }

    private struct Marker: Codable { let commit: String? }
}
