import Compression
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import EditRunKit

@Suite struct ScreenshotProcessorTests {
    private let encoder = FakeImageReencoder()
    private var processor: ImageIOScreenshotProcessor { ImageIOScreenshotProcessor(reencoder: encoder) }

    /// A PNG of `width`×`height` filled with `background`, with an optional `ink` rectangle covering the left third.
    private func png(width: Int = 120, height: Int = 240, background: CGColor, ink: CGColor? = nil) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(background)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let ink {
            ctx.setFillColor(ink)
            ctx.fill(CGRect(x: 0, y: 0, width: width / 3, height: height))
        }
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    private let blue = CGColor(red: 0, green: 0.2, blue: 0.9, alpha: 1)

    @Test func aScreenWithContentIsEncodedAndNotBlank() throws {
        let shot = try processor.process(png: png(background: white, ink: blue))
        #expect(shot.blank == false)
        #expect(shot.jpeg?.data == FakeImageReencoder.jpeg)
        #expect(encoder.calls == 1)
    }

    @Test func aSolidScreenIsBlankAndNothingIsEncoded() throws {
        let shot = try processor.process(png: png(background: blue))
        #expect(shot.blank)
        #expect(shot.jpeg == nil)
        #expect(encoder.calls == 0)
    }

    @Test func aFullyTransparentScreenCountsAsBlank() throws {
        let shot = try processor.process(png: png(background: CGColor(red: 0, green: 0, blue: 0, alpha: 0)))
        #expect(shot.blank)
    }

    @Test func undecodableBytesThrow() {
        #expect(throws: ImageReencodingError.undecodable) { try processor.process(png: Data("not an image".utf8)) }
    }

    @Test func anEncodingFailureIsPropagated() throws {
        encoder.failing = true
        #expect(throws: ImageReencodingError.undecodable) { try processor.process(png: png(background: white, ink: blue)) }
    }

    private func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)]
    }

    private func pngChunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let name = Array(type.utf8)
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in name + body {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let shifted: UInt32 = crc >> 1
                crc = (crc & 1) == 1 ? shifted ^ 0xEDB8_8320 : shifted
            }
        }
        return bigEndian(UInt32(body.count)) + name + body + bigEndian(~crc)
    }

    /// A valid 1-bit PNG of all-zero pixels: `width`×`height` on paper, a few KB on disk because zeros compress away.
    private func bombPNG(width: Int, height: Int) -> Data {
        let raw = [UInt8](repeating: 0, count: ((width + 7) / 8 + 1) * height)
        var packed = [UInt8](repeating: 0, count: raw.count / 100 + 1024)
        let count = compression_encode_buffer(&packed, packed.count, raw, raw.count, nil, COMPRESSION_ZLIB)
        // The Adler-32 of all-zero bytes: the first sum stays 1 and the second counts the bytes.
        let adler = (UInt32(raw.count % 65521) << 16) | 1
        let zlib: [UInt8] = [0x78, 0x9C] + Array(packed[0..<count]) + bigEndian(adler)
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let depthAndKind: [UInt8] = [1, 0, 0, 0, 0]
        let header = pngChunk("IHDR", bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + depthAndKind)
        return Data(signature + header + pngChunk("IDAT", zlib) + pngChunk("IEND", []))
    }

    @Test func aSmallFileDeclaringAHugeImageIsRefusedBeforeAnyDecoding() {
        let bomb = bombPNG(width: 8_000, height: 8_000)   // 64 MP
        #expect(bomb.count < 20_000)
        #expect(throws: ImageReencodingError.tooManyPixels) { try processor.process(png: bomb) }
        #expect(encoder.calls == 0)
    }

    @Test func theBudgetLeavesRoomForAnyDeviceScreen() {
        #expect(ImageIOScreenshotProcessor.maxPixels >= 3_000 * 3_000)
    }
}
