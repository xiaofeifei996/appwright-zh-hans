import Foundation

/// The 76-byte odc ("070707") cpio header: six-digit octal fields, then the name size and an
/// eleven-digit file size. Only the fields the extractor checks are kept.
public struct ODCHeader: Equatable, Sendable {
    public static let length = 76
    static let regularFile = 0o100000
    static let typeMask = 0o170000

    public let mode: Int
    public let nameSize: Int
    public let fileSize: Int

    public var isRegularFile: Bool { mode & Self.typeMask == Self.regularFile }

    /// Nil unless `bytes` holds a well-formed header (magic and all-octal fields).
    public static func parse(_ bytes: some Collection<UInt8>) -> ODCHeader? {
        let b = Array(bytes.prefix(length))
        guard b.count == length, b.prefix(6).elementsEqual("070707".utf8),
              b.dropFirst(6).allSatisfy({ (48...55).contains($0) }) else { return nil }
        func octal(_ range: Range<Int>) -> Int { b[range].reduce(0) { $0 * 8 + Int($1 - 48) } }
        return ODCHeader(mode: octal(18..<24), nameSize: octal(59..<65), fileSize: octal(65..<76))
    }
}
