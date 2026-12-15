import Foundation

/// The local copy the system document picker makes for a chosen file (`asCopy: true`). The copy lives in the app's
/// own tmp or Documents/Inbox, so whoever consumed it deletes it: a multi-gigabyte SDK zip must not linger. A file
/// outside those folders (opened in place) is never touched.
public enum PickedCopy {
    /// The folders iOS copies picked and incoming documents into.
    public static var systemOwnedFolders: [URL] {
        [URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory), URL.temporaryDirectory]
    }

    /// True when `url` sits inside one of `folders` (symlinks resolved, so /var and /private/var agree).
    public static func isOwned(_ url: URL, in folders: [URL]) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return folders.contains { path.hasPrefix($0.resolvingSymlinksInPath().standardizedFileURL.path + "/") }
    }

    /// Deletes `url` if it is a copy iOS made into one of `folders`; returns whether it did.
    @discardableResult
    public static func discard(_ url: URL, ownedFolders: [URL] = systemOwnedFolders,
                               remove: (URL) -> Void = { try? FileManager.default.removeItem(at: $0) }) -> Bool {
        guard isOwned(url, in: ownedFolders) else { return false }
        remove(url)
        return true
    }
}
