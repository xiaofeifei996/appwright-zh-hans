import Foundation

/// The icon files an exported app carries. Names follow the classic `CFBundleIconFiles` convention: the base name in the
/// plist, and the `@2x`/`@3x` files on disk at the pixel sizes below.
public enum ExportIcon {
    public struct File: Equatable, Sendable {
        public let name: String
        public let pixels: Int
    }

    public static let files: [File] = [
        File(name: "AppIcon60x60@2x.png", pixels: 120),       // iPhone
        File(name: "AppIcon60x60@3x.png", pixels: 180),       // iPhone Plus / Pro
        File(name: "AppIcon76x76@2x.png", pixels: 152),       // iPad
        File(name: "AppIcon83.5x83.5@2x.png", pixels: 167),   // iPad Pro
    ]

    static let phoneBaseNames = ["AppIcon60x60"]
    static let padBaseNames = ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"]
}

/// Pure transforms for the exported copy's Info.plist.
public enum ExportPlist {
    /// Returns a patched copy; `plist` is untouched. The bundle ID and every other key stay as they were.
    public static func patched(_ plist: [String: Any], displayName: String, bundleVersion: String,
                               usageDescriptions: [String: String]) -> [String: Any] {
        var out = plist
        out["CFBundleDisplayName"] = displayName
        out["CFBundleShortVersionString"] = "1.0"
        out["CFBundleVersion"] = bundleVersion
        out["CFBundleIcons"] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ExportIcon.phoneBaseNames]]
        out["CFBundleIcons~ipad"] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ExportIcon.padBaseNames]]
        for (key, value) in usageDescriptions { out[key] = value }
        return out
    }

    /// The `NS*UsageDescription` strings with non-empty text. The host passes its own Info.plist, so an exported app
    /// asks for permissions with the same wording as an app running inside Appwright.
    public static func usageDescriptions(from info: [String: Any]) -> [String: String] {
        info.reduce(into: [:]) { result, pair in
            guard pair.key.hasPrefix("NS"), pair.key.hasSuffix("UsageDescription"),
                  let text = pair.value as? String, !text.isEmpty else { return }
            result[pair.key] = text
        }
    }
}
