import Foundation

/// Naming for the run folder a launch from the Apps home screen writes (`runs/<name>/`, holding only `launch`).
public enum HomeLaunchRun {
    /// `<stamp>-<executable>-home`. The executable comes from an Info.plist, so it is reduced to a safe file name
    /// component; with nothing usable left, the bundle ID's last component stands in.
    public static func directoryName(stamp: String, executable: String?, bundleId: String) -> String {
        let fallback = bundleId.split(separator: ".").last.map(String.init) ?? ""
        let label = [executable, fallback].compactMap { $0.map(sanitized) }.first { !$0.isEmpty } ?? "app"
        return "\(stamp)-\(label)-home"
    }

    private static func sanitized(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return String(String.UnicodeScalarView(text.unicodeScalars.filter(allowed.contains)))
    }
}
