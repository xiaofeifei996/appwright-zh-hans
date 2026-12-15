import Foundation

/// Checks a custom endpoint's base URL. https anywhere; plain http only to this device or a private LAN address
/// (localhost, 127/8, ::1, 10/8, 172.16/12, 192.168/16, 169.254/16, fc00::/7, fe80::/10, and `*.local` mDNS names), so
/// a key never crosses the internet in the clear. Hostnames are matched as written, never resolved: `10.0.0.1.nip.io`
/// is a remote name, not a LAN address.
public enum EndpointURLValidator {
    public enum Rejection: Error, Equatable, Sendable {
        case malformed, unsupportedScheme, credentials, queryOrFragment, insecureRemoteHost

        public var message: String {
            switch self {
            case .malformed: "Enter a full URL, like https://example.com/v1."
            case .unsupportedScheme: "Use an https:// URL."
            case .credentials: "Remove the user name and password from the URL; put the key in the key field."
            case .queryOrFragment: "Remove the ? or # part of the URL."
            case .insecureRemoteHost: "Plain http only works for this device or your local network. Use https."
            }
        }
    }

    /// The URL to store, without a trailing slash.
    public static func validate(_ text: String) -> Result<URL, Rejection> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased() else {
            return .failure(.malformed)
        }
        guard scheme == "https" || scheme == "http" else { return .failure(.unsupportedScheme) }
        guard let host = components.host, !host.isEmpty else { return .failure(.malformed) }
        guard components.user == nil, components.password == nil else { return .failure(.credentials) }
        guard components.query == nil, components.fragment == nil else { return .failure(.queryOrFragment) }
        guard scheme == "https" || isLocal(host) else { return .failure(.insecureRemoteHost) }
        var normalized = components
        normalized.scheme = scheme
        while normalized.path.hasSuffix("/") { normalized.path.removeLast() }
        guard let url = normalized.url else { return .failure(.malformed) }
        return .success(url)
    }

    /// This device or a private network, by literal address or name.
    static func isLocal(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" { return true }
        if host.hasSuffix(".local"), host.count > ".local".count, !host.contains(":") { return true }
        if let v4 = ipv4(host) { return isPrivate(v4) }
        if let v6 = ipv6(host) { return isPrivateV6(v6) }
        return false
    }

    private static func isPrivate(_ a: [UInt8]) -> Bool {
        switch (a[0], a[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): true
        case (172, let b): (16...31).contains(b)
        default: false
        }
    }

    private static func isPrivateV6(_ a: [UInt8]) -> Bool {
        if a == [UInt8](repeating: 0, count: 15) + [1] { return true }  // ::1
        if a[0] & 0xFE == 0xFC { return true }  // fc00::/7
        if a[0] == 0xFE, a[1] & 0xC0 == 0x80 { return true }  // fe80::/10
        if a[0..<10].allSatisfy({ $0 == 0 }), a[10] == 0xFF, a[11] == 0xFF { return isPrivate(Array(a[12...])) }  // ::ffff:a.b.c.d
        return false
    }

    private static func ipv4(_ host: String) -> [UInt8]? {
        var address = in_addr()
        guard inet_pton(AF_INET, host, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    private static func ipv6(_ host: String) -> [UInt8]? {
        var address = in6_addr()
        guard inet_pton(AF_INET6, host, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }
}
