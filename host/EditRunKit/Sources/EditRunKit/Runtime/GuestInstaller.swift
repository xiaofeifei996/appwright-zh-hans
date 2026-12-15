import Foundation

/// A guest installed in LiveContainer's private-app layout.
public struct InstalledGuest: Equatable, Sendable {
    /// `<root>/Applications/<bundleId>.app`
    public let appURL: URL
    /// The data container folder name under `<root>/Data/Application/`; stable across reinstalls.
    public let dataUUID: String
    /// What LiveContainer calls `selected`: the bundle's folder name under `Applications/`.
    public var folderName: String { appURL.lastPathComponent }
}

public enum GuestInstallerError: Error, Equatable, Sendable {
    case invalidBundleId
    case missingApp
    case notInstalled
    /// The install isn't a plain directory directly under `Applications/` (e.g. a symlink); nothing was removed.
    case unsafeInstall
    /// No pristine snapshot of this app: it was installed before snapshots existed, or the snapshot was removed.
    case noSnapshot
}

/// Installs a built guest `.app` where the embedded LiveContainer runtime expects it:
/// `<root>/Applications/<bundleId>.app` with an `LCAppInfo.plist`, plus `<root>/Data/Application/<uuid>`.
/// `root` is the host's Documents directory (LiveContainer's `LC_HOME_PATH/Documents`).
public struct GuestInstaller {
    public let root: URL
    let fileManager: FileManager

    public init(root: URL, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    var applicationsURL: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var dataURL: URL { root.appendingPathComponent("Data/Application", isDirectory: true) }
    /// LiveContainer's AppSceneViewController bookmarks this folder for every launch; it must exist.
    var tweaksURL: URL { root.appendingPathComponent("Tweaks", isDirectory: true) }

    /// Copies `app` into place, replacing any previous install of `bundleId` but keeping its data container.
    @discardableResult
    public func install(app: URL, bundleId: String) throws -> InstalledGuest {
        guard Self.isSafeBundleId(bundleId) else { throw GuestInstallerError.invalidBundleId }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: app.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw GuestInstallerError.missingApp
        }

        let destination = applicationsURL.appendingPathComponent("\(bundleId).app", isDirectory: true)
        let dataUUID = existingDataUUID(at: destination) ?? UUID().uuidString
        for directory in [applicationsURL, dataURL.appendingPathComponent(dataUUID), tweaksURL] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let staging = applicationsURL.appendingPathComponent(".\(bundleId).app.staging", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        try fileManager.copyItem(at: app, to: staging)
        // Before LCAppInfo.plist exists LiveContainer won't touch the bundle; once it does, it patches it in place.
        try snapshotPristine(of: staging, bundleId: bundleId)
        try Self.appInfo(dataUUID: dataUUID).write(to: staging.appendingPathComponent("LCAppInfo.plist"))
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: staging, to: destination)
        return InstalledGuest(appURL: destination, dataUUID: dataUUID)
    }

    func existingDataUUID(at appURL: URL) -> String? {
        guard let plist = Self.plist(at: appURL.appendingPathComponent("LCAppInfo.plist")),
              let uuid = plist["LCDataUUID"] as? String, UUID(uuidString: uuid) != nil
        else { return nil }
        return uuid
    }

    /// A fresh LCAppInfo.plist. No `LCPatchRevision`, so LCAppInfo patches and signs the new binary.
    /// `LCContainers` matches LiveContainer's single-container upgrade path (LCContainer.swift `containers`).
    static func appInfo(dataUUID: String) throws -> Data {
        let info: [String: Any] = [
            "LCDataUUID": dataUUID,
            "LCContainers": [["folderName": dataUUID, "name": dataUUID]],
            "dontInjectTweakLoader": true,
            "dontLoadTweakLoader": true,
            "lcDisableSecItemHooks": true,
        ]
        return try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
    }

    /// Reverse-DNS characters only, no empty/leading-dot/`..` components: the id becomes a path component.
    static func isSafeBundleId(_ bundleId: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !bundleId.isEmpty, bundleId.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        return bundleId.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
    }
}
