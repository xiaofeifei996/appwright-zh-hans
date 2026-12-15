import Foundation

/// Which SDK version a slice zip is for: the `Version` in its `SDKSettings.json`, which every slice carries.
enum SliceZipVersion {
    /// Far above a real slice (tens of thousands of entries), far below what would exhaust memory reading the directory.
    private static let limits = ZipReader.Limits(maxEntries: 250_000, maxDirectoryBytes: 64 << 20)
    private static let settingsName = "SDKSettings.json"
    private static let maxSettingsBytes = 1 << 20

    /// Throws `SDKImportError.notASliceZip` for a zip that can't be read or doesn't declare a version.
    static func declared(by zipURL: URL) throws -> String {
        guard let zip = try? ZipReader(url: zipURL, limits: limits),
              let entry = zip.entries.first(where: { $0.name == settingsName && !$0.isDirectory && !$0.isSymlink }),
              entry.size <= maxSettingsBytes,
              let data = try? zip.data(of: entry),
              let version = SDKLocator.version(inSettings: data) else { throw SDKImportError.notASliceZip }
        return version
    }
}
