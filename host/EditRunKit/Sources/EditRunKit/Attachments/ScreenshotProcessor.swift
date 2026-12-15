import Foundation
import CoreGraphics
import ImageIO

/// What the host makes of the guest's `shot.png`.
public struct ProcessedShot: Equatable, Sendable {
    /// The JPEG to send, fitted by `ImageFit`; nil when the screenshot is blank.
    public let jpeg: EncodedImage?
    public let blank: Bool
    public init(jpeg: EncodedImage?, blank: Bool) { self.jpeg = jpeg; self.blank = blank }
}

public protocol ScreenshotProcessing: Sendable {
    /// Throws `ImageReencodingError` when the bytes aren't an image.
    func process(png: Data) throws -> ProcessedShot
}

/// Samples a small copy to catch a blank frame, then hands the real PNG to the reencoder.
public struct ImageIOScreenshotProcessor: ScreenshotProcessing {
    /// Long edge of the sample used for blank detection.
    static let sampleEdge = 64
    /// The most pixels a screenshot may declare, checked from the header before anything is decoded. A device
    /// screen is about 3 MP at 3x, so this leaves a wide margin while keeping a hostile header from reaching a decoder.
    static let maxPixels = 40_000_000
    private let reencoder: any ImageReencoding

    public init(reencoder: any ImageReencoding = ImageIOReencoder()) { self.reencoder = reencoder }

    public func process(png: Data) throws -> ProcessedShot {
        try Self.checkDeclaredSize(png)
        let sample = try Self.sample(png)
        if BlankImage.isBlank(rgba: sample) { return ProcessedShot(jpeg: nil, blank: true) }
        return ProcessedShot(jpeg: try reencoder.jpeg(png), blank: false)
    }

    /// Refuses an image whose header declares more than `maxPixels`, reading the size without decoding the pixels.
    static func checkDeclaredSize(_ data: Data) throws {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0
        else { throw ImageReencodingError.undecodable }
        let (pixels, overflowed) = width.multipliedReportingOverflow(by: height)
        guard !overflowed, pixels <= maxPixels else { throw ImageReencodingError.tooManyPixels }
    }

    /// RGBA bytes of a thumbnail, flattened on white so a transparent frame reads as blank.
    static func sample(_ data: Data) throws -> [UInt8] {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: sampleEdge,
                       kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options), thumb.width > 0, thumb.height > 0
        else { throw ImageReencodingError.undecodable }

        let width = thumb.width, height = thumb.height
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw ImageReencodingError.encodingFailed }
        return bytes
    }
}
