import Foundation

/// Apple's download-session cookie (`ADCDownloadAuth`), held in memory only. It is never
/// printed: description, debug description and reflection all show "<redacted>".
public struct AppleDownloadCookie: Sendable {
    private let name: String
    private let value: String

    /// Nil when the name or value could break out of a Cookie header.
    public init?(name: String, value: String) {
        guard Self.isToken(name), Self.isCookieValue(value) else { return nil }
        self.name = name
        self.value = value
    }

    /// Whether a cookie's domain is Apple's: `apple.com` or a name ending in `.apple.com`
    /// (a leading dot, as cookie stores write it, is ignored).
    private static let appleDomain = "apple.com"

    public static func isAppleDomain(_ domain: String) -> Bool {
        let name = domain.lowercased()
        let bare = name.hasPrefix(".") ? String(name.dropFirst()) : name
        return bare == appleDomain || bare.hasSuffix("." + appleDomain)
    }

    /// The value for a `Cookie` request header. Use it only to build that header.
    var headerValue: String { "\(name)=\(value)" }

    private static func isToken(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 && $0.value < 0x7F && !"()<>@,;:\\\"/[]?={}".unicodeScalars.contains($0) }
    }

    /// RFC 6265 cookie-octets: printable ASCII except space, quote, comma, semicolon, backslash.
    private static func isCookieValue(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 && $0.value < 0x7F && !"\",;\\".unicodeScalars.contains($0) }
    }
}

extension AppleDownloadCookie: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Supplies the signed-in session's download cookie (from the sign-in web view on device).
public protocol AppleSessionProvider: Sendable {
    func downloadCookie() async throws -> AppleDownloadCookie
}
