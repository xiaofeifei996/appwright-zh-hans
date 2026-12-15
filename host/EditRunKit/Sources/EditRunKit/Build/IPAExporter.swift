import Foundation

public enum ExportError: Error, Equatable, LocalizedError {
    /// No installed build to export.
    case needsBuild
    /// The app has no saved pristine build (it was installed before exports kept one). Building it again makes one.
    case needsRebuild
    /// The executable being exported is not a plain `MH_EXECUTE`. The pristine snapshot should always be one.
    case notStandalone
    case failed(String)

    /// One line for the sheet. Never carries a path.
    public var userMessage: String {
        switch self {
        case .needsBuild: RunLinkError.needsBuildMessage
        case .needsRebuild: "Build this app again to export it."
        case .notStandalone: "The saved build isn't a standalone app."
        case .failed(let reason): "Couldn't export: \(reason)"
        }
    }

    public var errorDescription: String? { userMessage }
}

/// File names for exports, shared by the exporter and the cache cleanup so both agree on `<name>.ipa`.
public enum ExportName {
    private static let removed = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)

    /// The project name as a safe single path component: no separators, colons or control characters, no leading dots.
    /// Nil when nothing usable is left.
    public static func safe(_ name: String) -> String? {
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.filter { !removed.contains($0) }))
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    public static func ipaName(for appName: String) -> String? { safe(appName).map { $0 + ".ipa" } }
}

/// Cached exports live in `Exports/<projectID>/`, so two projects with the same name never share a file and
/// cleaning one project's exports can't touch another's.
public enum ExportCache {
    public static func directory(for projectID: UUID, in root: URL) -> URL {
        root.appendingPathComponent(projectID.uuidString, isDirectory: true)
    }

    /// Deletes the project's cached exports. Used when a project is deleted. A missing folder is fine.
    public static func remove(projectID: UUID, in root: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: directory(for: projectID, in: root))
    }
}

/// Packages an installed build as an `.ipa` without copying it. The source is validated first (no symlinks, no hard
/// links, only plain files and folders, within the size limits), then streamed straight into the archive with the patched
/// plist and the icons added as in-memory entries. Nothing is written beside the source and no path in a guest-owned
/// folder is ever written through, so the original build is untouched by construction.
public struct IPAExporter: Sendable {
    /// Where this project's `.ipa` goes (`ExportCache.directory(for:in:)`).
    public let exportsDir: URL
    let fileManager: FileManager
    /// PNG data at a pixel size. Injected because rendering needs the UI layer.
    let icons: @Sendable (Int) throws -> Data
    let usage: [String: String]
    let limits: ZipLimits

    public static let maxPlistBytes = GuestInstaller.maxPlistBytes

    public init(exportsDir: URL, fileManager: FileManager = .default,
                icons: @escaping @Sendable (Int) throws -> Data, usage: [String: String], limits: ZipLimits = .export) {
        self.exportsDir = exportsDir
        self.fileManager = fileManager
        self.icons = icons
        self.usage = usage
        self.limits = limits
    }

    private static let machOHeaderBytes = 16
    private static let machOExecutable: UInt32 = 2
    private static let machO64Magic: UInt32 = 0xfeedfacf

    /// Throws `ExportError` for everything a person can act on, and `CancellationError` when the task was cancelled.
    public func export(app: URL, appName: String, bundleVersion: String) throws -> URL {
        do { return try run(app: app, appName: appName, bundleVersion: bundleVersion) }
        catch let error as ExportError { throw error }
        catch let error as CancellationError { throw error }
        catch BundleZipError.notFound { throw ExportError.needsBuild }
        catch let error as BundleZipError { throw ExportError.failed(Self.describe(error)) }
        catch let error as ZipWriter.ZipError { throw ExportError.failed(Self.describe(error)) }
        catch { throw ExportError.failed(error.localizedDescription) }
    }

    private func run(app: URL, appName: String, bundleVersion: String) throws -> URL {
        // 1. Validate the whole source before reading any of it (a symlinked root is refused here, by lstat).
        let provisional = "Payload/App.app"
        let walked = try BundleZipEntries.entries(of: app, under: provisional, limits: limits)

        // 2. The plist and the executable's header, through no-follow, regular-file, bounded reads.
        guard let plistData = ConfinedFile.read(under: app, path: ["Info.plist"], maxBytes: Self.maxPlistBytes),
              let original = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any]
        else { throw ExportError.failed("the app's Info.plist is unreadable") }
        guard let executable = original["CFBundleExecutable"] as? String, !executable.contains("/") else {
            throw ExportError.failed("the app's Info.plist has no executable")
        }
        try Self.requireStandalone(app: app, executable: executable)
        let bundleName = ExportName.safe(appName) ?? ExportName.safe(executable) ?? "App"
        let prefix = "Payload/\(bundleName).app"

        // 3. The archive's entries: the walked bundle, its plist replaced, the icons added.
        let patched = ExportPlist.patched(original, displayName: appName, bundleVersion: bundleVersion, usageDescriptions: usage)
        let patchedData = try PropertyListSerialization.data(fromPropertyList: patched, format: .xml, options: 0)
        var iconEntries: [ZipWriter.Entry] = []
        for icon in ExportIcon.files {
            iconEntries.append(.file("\(prefix)/\(icon.name)", data: try icons(icon.pixels), executable: false))
        }
        let iconPaths = Set(iconEntries.map(\.path))
        let plistPath = "\(prefix)/Info.plist"
        let entries = BundleZipEntries.rebase(walked, from: provisional, to: prefix)
            .filter { !iconPaths.contains($0.path) }
            .map { $0.path == plistPath ? ZipWriter.Entry.file(plistPath, data: patchedData, executable: false) : $0 }
            + iconEntries

        // 4. Write. Only this exporter's own earlier files are cleared; the partial file has a per-write name.
        try fileManager.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        try clearOwnFiles()
        let ipa = exportsDir.appendingPathComponent("\(bundleName).ipa")
        try ZipWriter.write(entries, to: ipa, limits: limits)
        return ipa
    }

    /// Earlier `.ipa` files and abandoned `.ipa.<id>.partial` files in this folder, nothing else. Exports run one at a
    /// time (`ExportSerializer`), so no partial here can belong to a live write.
    private func clearOwnFiles() throws {
        for name in try fileManager.contentsOfDirectory(atPath: exportsDir.path) where Self.isOwnFile(name) {
            try fileManager.removeItem(at: exportsDir.appendingPathComponent(name))
        }
    }

    static func isOwnFile(_ name: String) -> Bool {
        name.hasSuffix(".ipa") || (name.contains(".ipa.") && name.hasSuffix(".partial"))
    }

    /// A header read, not a full parse: 64-bit Mach-O magic and file type `MH_EXECUTE`.
    private static func requireStandalone(app: URL, executable: String) throws {
        guard let header = ConfinedFile.readPrefix(under: app, path: [executable], count: machOHeaderBytes) else {
            throw ExportError.failed("the app's executable is missing")
        }
        let words = (0..<4).map { i in
            header.subdata(in: i * 4..<i * 4 + 4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        }
        guard words[0] == machO64Magic, words[3] == machOExecutable else { throw ExportError.notStandalone }
    }

    private static func describe(_ error: BundleZipError) -> String {
        switch error {
        case .notFound: "the app is missing"
        case .symlink: "the app contains a symbolic link"
        case .hardLink: "the app contains a hard-linked file"
        case .unsupported: "the app contains a file that isn't a plain file"
        case .tooLarge: "the app is too large to export"
        case .unreadable: "a file in the app could not be read"
        }
    }

    private static func describe(_ error: ZipWriter.ZipError) -> String {
        switch error {
        case .tooLarge: "the app is too large to export"
        case .invalidName: "the app contains an invalid file name"
        case .unsupportedSource: "the app contains a file that isn't a plain file"
        case .changedWhileReading: "the app changed while it was being exported"
        }
    }
}
