import Foundation

public struct UninstallReport: Equatable, Sendable {
    /// False when there was nothing installed under that bundle ID.
    public let removedApp: Bool
    /// Data container folder names that were deleted.
    public let removedDataUUIDs: [String]
    /// Container names that were left alone: shared with another app, not a UUID, a symlink, or not a direct child
    /// of `Data/Application`. Reported verbatim so the caller can log them.
    public let skippedContainers: [String]
}

extension GuestInstaller {
    /// Removes the installed app and its data containers. The only paths it can delete are
    /// `Applications/<bundleId>.app` and `Data/Application/<uuid>`, where each `<uuid>` is named by that bundle's own
    /// `LCAppInfo.plist`, parses as a UUID, is a real (non-symlink) direct child of `Data/Application`, and is not
    /// referenced by another installed app. The app goes first, so a failure partway leaves at worst an unreferenced
    /// container, never an app with its data gone.
    @discardableResult
    public func uninstall(bundleId: String) throws -> UninstallReport {
        guard Self.isSafeBundleId(bundleId) else { throw GuestInstallerError.invalidBundleId }
        let appPath = applicationsURL.appendingPathComponent("\(bundleId).app", isDirectory: true)
        // attributesOfItem doesn't follow symlinks, so a dangling or planted link still counts as "something there".
        guard (try? fileManager.attributesOfItem(atPath: appPath.path)) != nil else {
            try removePristine(bundleId: bundleId)
            return UninstallReport(removedApp: false, removedDataUUIDs: [], skippedContainers: [])
        }
        guard let appURL = resolvedAppURL(bundleId: bundleId) else { throw GuestInstallerError.unsafeInstall }

        let named = Self.containerNames(in: Self.plist(at: appURL.appendingPathComponent("LCAppInfo.plist")))
        let shared = sharedContainerUUIDs(excluding: bundleId)

        var removable: [String] = []
        var skipped: [String] = []
        for name in named {
            guard let uuid = UUID(uuidString: name)?.uuidString else { skipped.append(name); continue }
            let target = dataURL.appendingPathComponent(name, isDirectory: true)
            guard (try? fileManager.attributesOfItem(atPath: target.path)) != nil else { continue }  // nothing to delete
            guard !shared.contains(uuid), let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true, values.isDirectory == true, Self.isDirectChild(target, of: dataURL)
            else { skipped.append(name); continue }
            removable.append(name)
        }

        try fileManager.removeItem(at: appURL)
        try removePristine(bundleId: bundleId)
        for name in removable {
            try fileManager.removeItem(at: dataURL.appendingPathComponent(name, isDirectory: true))
        }
        return UninstallReport(removedApp: true, removedDataUUIDs: removable, skippedContainers: skipped)
    }

    /// `LCDataUUID` plus every `LCContainers[].folderName`, de-duplicated by UUID value, in first-seen order.
    /// Names that aren't UUIDs are kept (once) so the caller can report them.
    static func containerNames(in info: [String: Any]?) -> [String] {
        var names: [String] = []
        if let uuid = info?["LCDataUUID"] as? String { names.append(uuid) }
        for container in info?["LCContainers"] as? [[String: Any]] ?? [] {
            if let folder = container["folderName"] as? String { names.append(folder) }
        }
        var seen = Set<String>()
        return names.filter { seen.insert(UUID(uuidString: $0)?.uuidString ?? $0).inserted }
    }

    /// Normalised UUIDs referenced by every other installed bundle's `LCAppInfo.plist`.
    private func sharedContainerUUIDs(excluding bundleId: String) -> Set<String> {
        var uuids = Set<String>()
        for other in installedBundleIDs() where other != bundleId {
            let info = Self.plist(at: applicationsURL.appendingPathComponent("\(other).app/LCAppInfo.plist"))
            for name in Self.containerNames(in: info) {
                if let uuid = UUID(uuidString: name)?.uuidString { uuids.insert(uuid) }
            }
        }
        return uuids
    }
}
