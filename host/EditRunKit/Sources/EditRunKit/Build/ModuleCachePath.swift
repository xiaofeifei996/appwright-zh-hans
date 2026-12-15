import Foundation

/// Where a build's Swift module cache lives. It holds modules compiled against one SDK, so each SDK version
/// gets its own folder: `caches/ModuleCache-<target>-<sdkVersion>`.
public enum ModuleCachePath {
    public static func url(caches: URL, target: String, sdkVersion: String) -> URL {
        caches.appendingPathComponent("ModuleCache-\(target)-\(safe(sdkVersion))", isDirectory: true)
    }

    /// The cache for builds that don't belong to a project (the Lab, probes): the SDK the locator resolves now.
    public static func url(caches: URL, target: String, sdks: SDKLocator, sdkName: String) -> URL {
        url(caches: caches, target: target, sdkVersion: sdks.sdkVersion(for: sdkName) ?? "none")
    }

    /// The unversioned `ModuleCache-<target>` folders earlier builds left behind (hundreds of MB each).
    public static func isLegacy(_ name: String, targets: [String]) -> Bool {
        targets.contains { name == "ModuleCache-\($0)" }
    }

    /// Deletes the legacy folders in `caches`. Best effort: a folder that can't be removed is left for the next launch.
    public static func removeLegacy(in caches: URL, targets: [String], fileManager fm: FileManager = .default) {
        let names = (try? fm.contentsOfDirectory(atPath: caches.path)) ?? []
        for name in names where isLegacy(name, targets: targets) {
            try? fm.removeItem(at: caches.appendingPathComponent(name))
        }
    }

    /// The version comes from a project manifest, so anything that isn't a plain name character can't reach the path.
    private static func safe(_ version: String) -> String {
        String(version.unicodeScalars.map { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(Character(scalar)) || "._-".unicodeScalars.contains(scalar))
                ? Character(scalar) : "_"
        })
    }
}
