import Foundation

/// A shared project's `project.json`. Version 1 held only the name, icon and template; version 2 adds every field
/// import needs to bring the project back as it was. `bundleID` is the base ID (the SideStore team suffix is added at
/// install time, never stored). Every field but `name` is optional and unknown keys are ignored, so any version decodes.
public struct SharedProjectManifest: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 2

    public var formatVersion: Int
    public var name: String
    public var icon: AppIcon
    public var template: ProjectTemplate?
    public var displayName: String?
    public var bundleID: String?
    public var build: BuildSettings?
    public var allowedDomains: [String]?
    public var fileOrder: [String]?
    public var assetOrder: [String]?
    public var origin: ProjectOrigin?
    /// Optional fields present but undecodable (an unknown enum case, a wrong type), dropped rather than failing the
    /// whole manifest. Not encoded.
    public private(set) var droppedFields: [String] = []
    /// Whether the JSON had `formatVersion` or `icon`, which every Appwright manifest has; a bare `{"name": …}` from
    /// some other tool doesn't make a tree a Share Source export. Not encoded.
    public private(set) var hasManifestMarker = true

    public init(project: Project) {
        formatVersion = Self.currentFormatVersion
        name = project.name
        icon = project.icon
        template = project.template
        displayName = project.displayName
        bundleID = project.bundleID
        build = project.build
        allowedDomains = project.allowedDomains
        fileOrder = project.fileOrder
        assetOrder = project.assetOrder
        origin = project.origin
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, name, icon, template, displayName, bundleID, build, allowedDomains, fileOrder, assetOrder, origin
    }

    /// Version 1 manifests have no `formatVersion`; one without an icon gets the icon derived from its name. Only `name`
    /// is required: any other field that doesn't decode is dropped and listed in `droppedFields`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        var dropped: [String] = []
        func optional<T: Decodable>(_ key: CodingKeys) -> T? {
            guard c.contains(key) else { return nil }
            do {
                if let value = try c.decodeIfPresent(T.self, forKey: key) { return value }
            } catch {}
            dropped.append(key.stringValue)
            return nil
        }
        formatVersion = optional(.formatVersion) ?? 1
        icon = optional(.icon) ?? .derived(from: name)
        template = optional(.template)
        displayName = optional(.displayName)
        bundleID = optional(.bundleID)
        build = optional(.build)
        allowedDomains = optional(.allowedDomains)
        fileOrder = optional(.fileOrder)
        assetOrder = optional(.assetOrder)
        origin = optional(.origin)
        droppedFields = dropped
        hasManifestMarker = c.contains(.formatVersion) || c.contains(.icon)
    }
}

public enum SourceArchiveError: Error, Equatable, LocalizedError {
    case symlink, hardLink, notPlainFile, tooLarge, unreadable

    public var errorDescription: String? {
        switch self {
        case .symlink: "the project contains a symbolic link"
        case .hardLink: "the project contains a hard-linked file"
        case .notPlainFile: "the project contains a file that isn't a plain file"
        case .tooLarge: "the project is too large to share (50 MB at most)"
        case .unreadable: "a file in the project could not be read"
        }
    }
}

/// The zip behind Share Source…: a project's source and nothing else. The entry list is explicit, so chats,
/// checkpoints, attachments and build records are left out by construction. Everything sits under one
/// folder named after the project. Symlinks, hard links and special files are refused as they are in an export.
public enum SourceArchive {
    public static let manifestName = "project.json"

    /// The suggested file name: `<Name>-source.zip`, with path separators made safe.
    public static func fileName(for project: Project) -> String { folderName(for: project) + "-source.zip" }

    public static func entries(project: Project, dir: URL) throws -> [ZipWriter.Entry] {
        let folder = folderName(for: project)
        var entries = [ZipWriter.Entry.directory(folder)]
        for name in project.fileOrder {
            entries.append(.file("\(folder)/\(name)", url: dir.appendingPathComponent(name), executable: false))
        }
        do {
            let assets = dir.appendingPathComponent(ProjectAssetStore.folderName)
            entries += try BundleZipEntries.entries(of: assets, under: "\(folder)/\(ProjectAssetStore.folderName)", limits: .source)
        } catch BundleZipError.notFound {
            // No assets folder: nothing to include.
        } catch let error as BundleZipError {
            throw describe(error)
        }
        for (source, name) in [(dir.appendingPathComponent(PackagesResolved.fileName), PackagesResolved.fileName),
                               (dir.appendingPathComponent("agent/\(ProjectNotes.fileName)"), ProjectNotes.fileName)]
        where (try? FileManager.default.attributesOfItem(atPath: source.path)) != nil {
            entries.append(.file("\(folder)/\(name)", url: source, executable: false))
        }
        let manifest = JSONEncoder()
        manifest.outputFormatting = [.prettyPrinted, .sortedKeys]
        entries.append(.file("\(folder)/\(manifestName)", data: try manifest.encode(SharedProjectManifest(project: project)), executable: false))
        return entries
    }

    /// Writes the archive to `url`, replacing what is there; a failure leaves nothing at `url`.
    public static func write(project: Project, dir: URL, to url: URL) throws {
        let entries = try entries(project: project, dir: dir)
        do {
            try ZipWriter.write(entries, to: url, limits: .source)
        } catch let error as ZipWriter.ZipError {
            switch error {
            case .tooLarge: throw SourceArchiveError.tooLarge
            case .invalidName, .unsupportedSource: throw SourceArchiveError.notPlainFile
            case .changedWhileReading: throw SourceArchiveError.unreadable
            }
        }
    }

    /// The project's name as one safe path component: no separators or colons, no `..`, never empty.
    static func folderName(for project: Project) -> String {
        var name = project.name
        for unsafe in ["/", "\\", ":", "\0"] { name = name.replacingOccurrences(of: unsafe, with: "-") }
        name = String(name.drop { $0 == "." }).replacingOccurrences(of: "..", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Project" : name
    }

    private static func describe(_ error: BundleZipError) -> SourceArchiveError {
        switch error {
        case .symlink: .symlink
        case .hardLink: .hardLink
        case .unsupported: .notPlainFile
        case .tooLarge: .tooLarge
        case .notFound, .unreadable: .unreadable
        }
    }
}
