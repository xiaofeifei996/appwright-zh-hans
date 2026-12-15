import Foundation

/// An installed guest as read back from disk, without reinstalling or compiling anything.
public struct InstalledApp: Equatable, Sendable {
    public let guest: InstalledGuest
    /// `CFBundleExecutable` from the bundle's Info.plist.
    public let executable: String
    /// `CFBundleVersion` as an integer, when it is one.
    public let buildNumber: Int?
    /// Modification time of `LCAppInfo.plist`. Written on install, but LiveContainer also rewrites that file when it
    /// signs or patches the bundle, so it can move after a launch. Only a tie-break for apps with no recorded launch.
    public let installedAt: Date
}

extension GuestInstaller {
    /// Rebuilds the `InstalledGuest` for `bundleId` from the installed bundle's `LCAppInfo.plist`.
    public func installed(bundleId: String) throws -> InstalledApp {
        guard Self.isSafeBundleId(bundleId) else { throw GuestInstallerError.invalidBundleId }
        guard let appURL = resolvedAppURL(bundleId: bundleId) else { throw GuestInstallerError.notInstalled }
        let infoURL = appURL.appendingPathComponent("LCAppInfo.plist")
        guard let dataUUID = existingDataUUID(at: appURL),
              let executable = Self.plist(at: appURL.appendingPathComponent("Info.plist"))?["CFBundleExecutable"] as? String,
              let installedAt = (try? fileManager.attributesOfItem(atPath: infoURL.path))?[.modificationDate] as? Date
        else { throw GuestInstallerError.notInstalled }
        let version = Self.plist(at: appURL.appendingPathComponent("Info.plist"))?["CFBundleVersion"] as? String
        return InstalledApp(guest: InstalledGuest(appURL: appURL, dataUUID: dataUUID),
                            executable: executable, buildNumber: version.flatMap(Int.init), installedAt: installedAt)
    }

    /// Bundle IDs of every `*.app` directly under `Applications/`, sorted. Staging folders (dot-prefixed),
    /// symlinks, plain files and unsafe names are skipped.
    public func installedBundleIDs() -> [String] {
        let entries = (try? fileManager.contentsOfDirectory(
            at: applicationsURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        return entries.compactMap { url -> String? in
            let name = url.lastPathComponent
            guard name.hasSuffix(".app"), !name.hasPrefix(".") else { return nil }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { return nil }
            let bundleId = String(name.dropLast(".app".count))
            return Self.isSafeBundleId(bundleId) ? bundleId : nil
        }.sorted()
    }

    /// `Applications/<bundleId>.app` if it is a real directory (not a symlink) that resolves to a direct child of
    /// the resolved `Applications` folder. Everything that reads or deletes an install goes through this.
    func resolvedAppURL(bundleId: String) -> URL? {
        guard Self.isSafeBundleId(bundleId) else { return nil }
        let url = applicationsURL.appendingPathComponent("\(bundleId).app", isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true, values.isDirectory == true,
              Self.isDirectChild(url, of: applicationsURL)
        else { return nil }
        return url
    }

    /// True if `url`, after resolving symlinks, is exactly one path component below `parent` (also resolved).
    static func isDirectChild(_ url: URL, of parent: URL) -> Bool {
        let child = url.resolvingSymlinksInPath().standardizedFileURL
        let base = parent.resolvingSymlinksInPath().standardizedFileURL
        return child.deletingLastPathComponent().path == base.path && child.lastPathComponent == url.lastPathComponent
    }

    /// Guests own their bundle, so a plist in it is untrusted: a FIFO would hang the reader and a huge one would
    /// exhaust memory. Read it through `ConfinedFile` (no-follow, regular file, bounded) instead of `Data(contentsOf:)`.
    static func plist(at url: URL) -> [String: Any]? {
        guard let data = ConfinedFile.read(under: url.deletingLastPathComponent(), path: [url.lastPathComponent],
                                           maxBytes: maxPlistBytes) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// The most a guest's Info.plist or LCAppInfo.plist may weigh. Real ones are a few KB.
    public static let maxPlistBytes = 1_000_000
}
