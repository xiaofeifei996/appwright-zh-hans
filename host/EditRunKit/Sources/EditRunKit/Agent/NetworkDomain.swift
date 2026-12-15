import Foundation

/// A network destination an app may be approved to reach: a host with an optional port, in the one canonical spelling
/// the project's approved list stores and compares (`komga.local:25600`, `api.open-meteo.com`, `[::1]:8080`).
public struct NetworkDomain: Equatable, Sendable {
    /// The host without brackets: a lowercase name, an IPv4 literal or an IPv6 literal.
    public let host: String
    public let port: Int?
    /// Whether the host is on this device's own network: `localhost`, `.local` names, and loopback, private and
    /// link-local addresses.
    public let isLocal: Bool

    /// The canonical `host[:port]`, with an IPv6 host in brackets.
    public var value: String {
        let name = host.contains(":") ? "[\(host)]" : host
        return port.map { "\(name):\($0)" } ?? name
    }

    public static let maxPort = 65_535
    private static let maxHostLength = 253
    private static let maxLabelLength = 63

    /// Checks and normalizes a model-supplied domain. The message is written for the model to act on.
    public static func parse(_ raw: String) -> Result<NetworkDomain, ToolInputError> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func fail(_ why: String) -> Result<NetworkDomain, ToolInputError> {
            .failure(ToolInputError("\"\(raw)\" isn't a valid domain: \(why) "
                + "Give a host with an optional port, such as api.example.com or komga.local:25600."))
        }
        guard !text.isEmpty else { return fail("it is empty.") }
        if text.contains("://") { return fail("leave out the scheme.") }
        if text.contains(where: \.isWhitespace) { return fail("it has a space.") }
        if text.contains("*") { return fail("wildcards aren't allowed; name each host.") }
        if let bad = text.first(where: { "/?#@\\".contains($0) }) { return fail("\"\(bad)\" isn't allowed (no path, query or credentials).") }
        guard text.allSatisfy({ $0.isASCII }) else { return fail("use ASCII only (punycode for international names).") }

        let (hostText, portText): (String, String?)
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return fail("the IPv6 address has no closing bracket.") }
            hostText = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            if rest.isEmpty { portText = nil } else if rest.hasPrefix(":") { portText = String(rest.dropFirst()) } else {
                return fail("unexpected text after the IPv6 address.")
            }
            guard isIPv6(hostText) else { return fail("the bracketed host isn't an IPv6 address.") }
        } else if text.filter({ $0 == ":" }).count > 1 {
            guard isIPv6(text) else { return fail("too many colons.") }
            (hostText, portText) = (text, nil)
        } else if let colon = text.firstIndex(of: ":") {
            (hostText, portText) = (String(text[..<colon]), String(text[text.index(after: colon)...]))
        } else {
            (hostText, portText) = (text, nil)
        }

        var port: Int?
        if let portText {
            guard !portText.isEmpty, portText.allSatisfy(\.isNumber), let number = Int(portText),
                  (1...maxPort).contains(number) else { return fail("the port must be a number from 1 to \(maxPort).") }
            port = number
        }
        let isIPv6Host = hostText.contains(":")
        if !isIPv6Host, let problem = hostnameProblem(hostText) { return fail(problem) }
        return .success(NetworkDomain(host: hostText, port: port, isLocal: isLocalHost(hostText)))
    }

    // MARK: Host checks

    /// Why `host` is neither a hostname nor an IPv4 literal, or nil if it is one of them.
    private static func hostnameProblem(_ host: String) -> String? {
        guard !host.isEmpty else { return "the host is empty." }
        guard host.count <= maxHostLength else { return "the host is too long." }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard !label.isEmpty else { return "it has an empty part between dots." }
            guard label.count <= maxLabelLength else { return "a part of the host is too long." }
            guard label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return "the host has a character a hostname can't." }
            guard !label.hasPrefix("-"), !label.hasSuffix("-") else { return "a part of the host starts or ends with a hyphen." }
        }
        if labels.last?.allSatisfy(\.isNumber) == true, ipv4Octets(host) == nil {
            return "it looks like an IPv4 address but isn't one."
        }
        return nil
    }

    private static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard part.allSatisfy(\.isNumber), part.count == 1 || !part.hasPrefix("0"),
                  let value = Int(part), value <= 255 else { return nil }
            octets.append(value)
        }
        return octets
    }

    private static func isIPv6(_ text: String) -> Bool {
        var address = in6_addr()
        return text.withCString { inet_pton(AF_INET6, $0, &address) } == 1
    }

    private static func ipv6Bytes(_ text: String) -> [UInt8]? {
        var address = in6_addr()
        guard text.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    // MARK: Classification

    private static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if let octets = ipv4Octets(host) { return isLocalIPv4(octets) }
        if let bytes = ipv6Bytes(host) { return isLocalIPv6(bytes) }
        return false
    }

    private static func isLocalIPv4(_ o: [Int]) -> Bool {
        switch (o[0], o[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): true
        case (172, 16...31): true
        default: false
        }
    }

    private static func isLocalIPv6(_ b: [UInt8]) -> Bool {
        let isLoopback = b.dropLast().allSatisfy { $0 == 0 } && b[15] == 1
        let isLinkLocal = b[0] == 0xFE && (b[1] & 0xC0) == 0x80
        let isUniqueLocal = (b[0] & 0xFE) == 0xFC
        return isLoopback || isLinkLocal || isUniqueLocal
    }
}
