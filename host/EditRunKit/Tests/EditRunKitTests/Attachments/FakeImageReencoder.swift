import Foundation
@testable import EditRunKit

/// Counts encodes and answers with fixed bytes, so tests don't depend on ImageIO.
final class FakeImageReencoder: ImageReencoding, @unchecked Sendable {
    static let jpeg = Data("JPEG".utf8)
    private let lock = NSLock()
    private var _calls = 0
    var failing = false
    var calls: Int { lock.withLock { _calls } }
    func jpeg(_ data: Data) throws -> EncodedImage {
        lock.withLock { _calls += 1 }
        if failing { throw ImageReencodingError.undecodable }
        return EncodedImage(data: Self.jpeg, width: 4, height: 3)
    }
}
