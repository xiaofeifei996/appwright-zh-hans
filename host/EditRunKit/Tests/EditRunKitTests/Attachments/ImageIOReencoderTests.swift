import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import EditRunKit

@Suite struct ImageIOReencoderTests {
    private let encoder = ImageIOReencoder()

    private func solid(_ w: Int, _ h: Int, _ color: CGColor, opaque: Bool = true) throws -> CGImage {
        let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return try #require(ctx.makeImage())
    }

    private func encode(_ images: [CGImage], type: String, properties: [CFString: Any]? = nil) throws -> Data {
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, type as CFString, images.count, nil))
        for image in images { CGImageDestinationAddImage(dest, image, properties as CFDictionary?) }
        try #require(CGImageDestinationFinalize(dest))
        return data as Data
    }

    /// The RGB of one pixel of decoded JPEG bytes.
    private func pixel(_ jpeg: Data, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int) {
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func isJPEG(_ data: Data) -> Bool { data.starts(with: [0xFF, 0xD8, 0xFF]) }

    @Test func aPNGWithAlphaBecomesAJPEGFlattenedOnWhite() throws {
        let clear = try solid(40, 30, CGColor(red: 0, green: 0, blue: 0, alpha: 0), opaque: false)
        let out = try encoder.jpeg(encode([clear], type: "public.png"))
        #expect(isJPEG(out.data))
        #expect(out.width == 40 && out.height == 30)
        let p = try pixel(out.data, x: 0, y: 0)
        #expect(p.r > 240 && p.g > 240 && p.b > 240)
    }

    @Test func aGIFSendsItsFirstFrame() throws {
        let red = try solid(20, 20, CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let blue = try solid(20, 20, CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let out = try encoder.jpeg(encode([red, blue], type: "com.compuserve.gif"))
        let p = try pixel(out.data, x: 10, y: 10)
        #expect(p.r > 200 && p.b < 80)
    }

    @Test func exifOrientationIsAppliedSoTheDimensionsSwap() throws {
        let image = try solid(200, 100, CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        let rotated = try encode([image], type: "public.jpeg", properties: [kCGImagePropertyOrientation: 6])
        let out = try encoder.jpeg(rotated)
        #expect(out.width == 100 && out.height == 200)
    }

    @Test func aLargeImageIsScaledIntoTheLimits() throws {
        let big = try solid(3000, 2000, CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        let out = try encoder.jpeg(encode([big], type: "public.png"))
        #expect(max(out.width, out.height) <= ImageFit.maxLongEdge)
        #expect(out.width * out.height <= ImageFit.maxPixels)
        #expect(Double(out.width) / Double(out.height) > 1.49 && Double(out.width) / Double(out.height) < 1.51)
    }

    @Test func aHEICFixtureBecomesAJPEGWithinTheLimits() throws {
        let url = try #require(Bundle.module.url(forResource: "sample", withExtension: "heic", subdirectory: "Fixtures/Images"))
        let out = try encoder.jpeg(Data(contentsOf: url))
        #expect(isJPEG(out.data))
        #expect(max(out.width, out.height) <= ImageFit.maxLongEdge)
        #expect(out.width * out.height <= ImageFit.maxPixels)
    }

    @Test func garbageBytesThrow() {
        #expect(throws: ImageReencodingError.self) { try encoder.jpeg(Data("not an image".utf8)) }
    }
}
