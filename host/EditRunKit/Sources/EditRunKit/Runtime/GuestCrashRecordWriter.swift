import Foundation

/// Writes records in the format `GuestCrashParser` reads and the guest's C capture produces. The simulator's stub
/// runtime uses it to leave the same files a real guest would.
public enum GuestCrashRecordWriter {
    public static func signalRecord(signal: Int32, name: String, address: String = "0x0", frames: [String]) -> String {
        "osw-crash 1\nkind signal\nsignal \(signal) \(name)\naddr \(address)\nframes\n\(lines(frames))end\n"
    }

    public static func exceptionRecord(name: String, reason: String, frames: [String]) -> String {
        "osw-crash 1\nkind exception\nname \(escape(name))\nreason \(escape(reason))\nframes\n\(lines(frames))end\n"
    }

    /// Backslash, newline and carriage return, so a value never ends its line (the C capture does the same).
    static func escape(_ value: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out.append(contentsOf: "\\\\".unicodeScalars)
            case "\n": out.append(contentsOf: "\\n".unicodeScalars)
            case "\r": out.append(contentsOf: "\\r".unicodeScalars)
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    private static func lines(_ frames: [String]) -> String {
        frames.map { $0.replacingOccurrences(of: "\n", with: " ") + "\n" }.joined()
    }
}
