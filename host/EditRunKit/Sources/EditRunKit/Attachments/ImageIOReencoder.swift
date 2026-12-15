import Foundation
import CoreGraphics
import ImageIO

/// `ImageReencoding` over ImageIO. PNG, JPEG, HEIC, WebP and GIF (first frame) go in; JPEG at quality 0.85 comes out.
public struct ImageIOReencoder: ImageReencoding {
    /// A source bigger than this is refused rather than decoded, so a small file can't expand into gigabytes.
    static let maxSourcePixels = 200_000_000
    static let quality = 0.85

    public init() {}

    public func jpeg(_ data: Data) throws -> EncodedImage {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, noCache), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int, pixelWidth > 0, pixelHeight > 0
        else { throw ImageReencodingError.undecodable }
        guard pixelWidth * pixelHeight <= Self.maxSourcePixels else { throw ImageReencodingError.tooManyPixels }

        // Orientations 5...8 turn the image on its side, which the thumbnail's transform applies.
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let sideways = (5...8).contains(orientation)
        let size = ImageFit.size(width: sideways ? pixelHeight : pixelWidth, height: sideways ? pixelWidth : pixelHeight)

        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height)] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw ImageReencodingError.undecodable }

        // Draw onto white at exactly the fitted size: JPEG has no alpha, and ImageIO's rounding can be a pixel off.
        guard let ctx = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ImageReencodingError.encodingFailed }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        guard let flat = ctx.makeImage() else { throw ImageReencodingError.encodingFailed }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else {
            throw ImageReencodingError.encodingFailed
        }
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality: Self.quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ImageReencodingError.encodingFailed }
        return EncodedImage(data: out as Data, width: size.width, height: size.height)
    }
}
