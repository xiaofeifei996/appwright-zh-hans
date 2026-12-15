import Foundation

/// An IP address, v4 as one 32-bit value and v6 as its 16 bytes.
public enum IPAddress: Equatable, Sendable {
    case v4(UInt32)
    case v6([UInt8])

    /// Parses `host` as an IP literal, or nil for a name. IPv4 follows `inet_aton`, so `2130706433`, `0x7f.1` and
    /// `127.1` are literals; IPv6 may be bracketed.
    public static func parseLiteral(_ host: String) -> IPAddress? {
        var text = host
        if text.hasPrefix("[") && text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        if text.contains(":") {
            var addr = in6_addr()
            guard text.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") }),
                  inet_pton(AF_INET6, text, &addr) == 1 else { return nil }
            return .v6(withUnsafeBytes(of: addr) { Array($0) })
        }
        // inet_aton also stops at stray characters, so only hand it what could be a numeric host.
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "." || $0 == "x" || $0 == "X") }) else { return nil }
        var addr = in_addr()
        guard inet_aton(text, &addr) == 1 else { return nil }
        return .v4(UInt32(bigEndian: addr.s_addr))
    }

    /// Whether the address is in a range an agent-chosen download must never reach.
    public var isBlocked: Bool {
        switch self {
        case .v4(let value):
            return Self.blockedV4.contains { $0.contains(value) }
        case .v6(let bytes):
            if let embedded = Self.embeddedV4(in: bytes) { return IPAddress.v4(embedded).isBlocked }
            return Self.blockedV6.contains { $0.contains(bytes) }
        }
    }

    // MARK: Blocked ranges

    struct V4Range {
        let base: UInt32, prefix: Int
        func contains(_ value: UInt32) -> Bool {
            let mask: UInt32 = prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix)
            return value & mask == base & mask
        }
    }
    struct V6Range {
        let base: [UInt8], prefix: Int
        func contains(_ bytes: [UInt8]) -> Bool {
            guard bytes.count == 16 else { return false }
            let whole = prefix / 8, rest = prefix % 8
            if bytes[..<whole] != base[..<whole] { return false }
            guard rest > 0 else { return true }
            let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - rest))
            return bytes[whole] & mask == base[whole] & mask
        }
    }

    /// Unspecified, private, CGNAT, loopback, link-local, multicast and reserved IPv4.
    static let blockedV4: [V4Range] = [
        (0x0000_0000, 8), (0x0A00_0000, 8), (0x6440_0000, 10), (0x7F00_0000, 8), (0xA9FE_0000, 16),
        (0xAC10_0000, 12), (0xC0A8_0000, 16), (0xE000_0000, 4), (0xF000_0000, 4),
    ].map { V4Range(base: $0.0, prefix: $0.1) }

    /// `::` and the rest of `::/96`, loopback, unique-local, link-local and multicast. IPv4-mapped (`::ffff:0:0/96`),
    /// NAT64 (`64:ff9b::/96`) and 6to4 (`2002::/16`) addresses are judged by the IPv4 address inside them instead.
    static let blockedV6: [V6Range] = [
        (padded([]), 96), (padded([0xFC]), 7), (padded([0xFE, 0x80]), 10), (padded([0xFF]), 8),
    ].map { V6Range(base: $0.0, prefix: $0.1) }

    private static func padded(_ head: [UInt8]) -> [UInt8] { head + [UInt8](repeating: 0, count: 16 - head.count) }

    private static func embeddedV4(in b: [UInt8]) -> UInt32? {
        func word(_ i: Int) -> UInt32 { b[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF { return word(12) }
        if b[0] == 0x00, b[1] == 0x64, b[2] == 0xFF, b[3] == 0x9B, b[4..<12].allSatisfy({ $0 == 0 }) { return word(12) }
        if b[0] == 0x20, b[1] == 0x02 { return word(2) }
        return nil
    }
}

/// Resolves a hostname to every address it maps to.
public protocol HostResolving: Sendable {
    func resolve(_ host: String) async throws -> [IPAddress]
}

/// Resolves with `getaddrinfo` off the calling task.
public struct SystemHostResolver: HostResolving {
    public init() {}

    public func resolve(_ host: String) async throws -> [IPAddress] {
        try await Task.detached {
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var head: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(host, nil, &hints, &head)
            guard status == 0, let first = head else { throw AssetDownloadError.unresolvable(host) }
            defer { freeaddrinfo(first) }
            var found: [IPAddress] = []
            for info in sequence(first: first, next: { $0.pointee.ai_next }) {
                guard let address = info.pointee.ai_addr else { continue }
                if let parsed = IPAddress(sockaddr: address) { found.append(parsed) }
            }
            return found
        }.value
    }
}

extension IPAddress {
    /// The address in a `sockaddr` (v4 or v6), or nil for another family.
    public init?(sockaddr pointer: UnsafePointer<sockaddr>) {
        switch Int32(pointer.pointee.sa_family) {
        case AF_INET:
            let value = pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            self = .v4(UInt32(bigEndian: value))
        case AF_INET6:
            let bytes = pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) }
            }
            self = .v6(bytes)
        default: return nil
        }
    }
}

/// Decides whether a download URL may be fetched. Runs before every connection, including each redirect hop.
public enum AssetURLGuard {
    public static func check(_ url: URL, resolver: any HostResolving) async -> Result<URL, AssetDownloadError> {
        guard url.scheme?.lowercased() == "https" else { return .failure(.notHTTPS) }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if components?.user != nil || components?.password != nil { return .failure(.hasCredentials) }
        var host = (components?.host ?? "").lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return .failure(.noHost) }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "local" || host.hasSuffix(".local") {
            return .failure(.blockedHost(host))
        }
        if let literal = IPAddress.parseLiteral(host) {
            return literal.isBlocked ? .failure(.blockedHost(host)) : .success(url)
        }
        if host.contains(":") { return .failure(.blockedHost(host)) }
        let addresses: [IPAddress]
        do { addresses = try await resolver.resolve(host) } catch { return .failure(.unresolvable(host)) }
        guard !addresses.isEmpty else { return .failure(.unresolvable(host)) }
        return addresses.contains(where: \.isBlocked) ? .failure(.blockedHost(host)) : .success(url)
    }
}
