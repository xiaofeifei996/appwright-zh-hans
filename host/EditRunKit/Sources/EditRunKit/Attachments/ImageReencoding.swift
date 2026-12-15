import Foundation

public struct EncodedImage: Equatable, Sendable {
    public let data: Data
    public let width: Int
    public let height: Int
    public init(data: Data, width: Int, height: Int) { self.data = data; self.width = width; self.height = height }
}

public enum ImageReencodingError: Error, Equatable, Sendable {
    case undecodable
    case tooManyPixels
    case encodingFailed
}

/// Turns any image the picker can give into the JPEG the API accepts, scaled to `ImageFit`'s limits.
public protocol ImageReencoding: Sendable {
    func jpeg(_ data: Data) throws -> EncodedImage
}
