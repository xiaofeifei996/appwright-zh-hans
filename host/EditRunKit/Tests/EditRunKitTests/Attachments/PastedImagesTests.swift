import Testing
import Foundation
import ImageIO
@testable import EditRunKit

private struct FakePasteboard: PasteboardImageReading {
    var hasImages = true
    var files: [URL] = []
    var raw: RawPastedImage?
    var other: Data?
    func imageFileURLs() -> [URL] { files }
    func rawImage() -> RawPastedImage? { raw }
    func otherImageData() -> Data? { other }
}

private final class CountingDecoder: @unchecked Sendable {
    var calls = 0
    var output: Data?
    func callAsFunction(_ data: Data, _ maxPixel: Int) -> Data? { calls += 1; return output }
}

@Suite struct PastedImagesTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)")
    private static let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0, count: 32)

    @Test func aPastedImageBecomesAReadyAttachmentNamedPastedImage() throws {
        let out = PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: Self.pngHeader, fileExtension: "png")), into: root)
        #expect(out.count == 1 && out[0].name == "Pasted Image.png")
        let staged = try out[0].result.get()
        #expect(staged.kind == .image && staged.bytes == Self.pngHeader.count)
        var draft = AttachmentDraft()
        out.forEach { draft.add(name: $0.name, $0.result) }
        #expect(draft.readyFiles.count == 1)
    }

    @Test func aPasteboardWithoutImagesStagesNothingSoTextPastesStayText() {
        #expect(PastedImages.stage(from: FakePasteboard(hasImages: false, raw: RawPastedImage(data: Self.pngHeader, fileExtension: "png")), into: root).isEmpty)
    }

    @Test func bytesThatAreNotAnImageAreRejectedLikeAPickedFile() {
        let out = PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: Data("not a png at all".utf8), fileExtension: "png")), into: root)
        guard case .failure(.contentMismatch) = out[0].result else { Issue.record("expected a content mismatch"); return }
    }

    @Test func aTooLargeImageIsRejectedWithTheSizeReason() {
        let big = Self.pngHeader + Data(count: AttachmentLimits.fileBytes)
        let out = PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: big, fileExtension: "png")), into: root)
        guard case .failure(.tooLarge) = out[0].result else { Issue.record("expected tooLarge"); return }
    }

    @Test func aCopiedImageFileKeepsItsOwnName() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("cat.png")
        try Self.pngHeader.write(to: file)
        let out = PastedImages.stage(from: FakePasteboard(files: [file]), into: root.appendingPathComponent("s"))
        #expect(out.map(\.name) == ["cat.png"])
        #expect((try? out[0].result.get()) != nil)
    }

    @Test func fileCopiesBeyondTheRemainingRoomAreNotStaged() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = try (1...6).map { n -> URL in
            let f = root.appendingPathComponent("\(n).png"); try Self.pngHeader.write(to: f); return f
        }
        #expect(PastedImages.stage(from: FakePasteboard(files: files), into: root.appendingPathComponent("s"), limit: 2).count == 2)
        #expect(PastedImages.stage(from: FakePasteboard(files: files), into: root.appendingPathComponent("s"), limit: 0).isEmpty)
    }

    @Test func twoPastesStageToDistinctCopiesAndCommitWithCollisionFreeNames() throws {
        let a = try PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: Self.pngHeader, fileExtension: "png")), into: root)[0].result.get()
        let b = try PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: Self.pngHeader, fileExtension: "png")), into: root)[0].result.get()
        #expect(a.url != b.url)
        let store = ProjectAttachmentStore(directory: root.appendingPathComponent("Attachments"))
        let refs = try store.commit([a, b])
        #expect(Set(refs.map(\.name)).count == 2)
    }

    private static let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 7, count: 64)

    @Test func aJpegIsStagedAsJpgWithItsOriginalBytes() throws {
        let decoder = CountingDecoder()
        let out = PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: Self.jpegBytes, fileExtension: "jpg")),
                                     into: root, downsample: decoder.callAsFunction)
        #expect(out[0].name == "Pasted Image.jpg")
        let staged = try out[0].result.get()
        #expect(try Data(contentsOf: staged.url) == Self.jpegBytes)
        #expect(decoder.calls == 0, "raw bytes are never decoded")
    }

    @Test func aHeicIsStagedAsHeic() throws {
        let heic = Data([0, 0, 0, 24]) + Data("ftypheic".utf8) + Data(repeating: 0, count: 32)
        let out = PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: heic, fileExtension: "heic")), into: root)
        #expect(out[0].name == "Pasted Image.heic")
        #expect(try Data(contentsOf: out[0].result.get().url) == heic)
    }

    @Test func anOversizeRawImageIsRejectedWithoutDecoding() {
        let decoder = CountingDecoder()
        decoder.output = Self.pngHeader
        let big = Self.jpegBytes + Data(count: AttachmentLimits.fileBytes)
        let out = PastedImages.stage(from: FakePasteboard(raw: RawPastedImage(data: big, fileExtension: "jpg")),
                                     into: root, downsample: decoder.callAsFunction)
        guard case .failure(.tooLarge) = out[0].result else { Issue.record("expected tooLarge"); return }
        #expect(decoder.calls == 0)
    }

    @Test func anOversizeFallbackImageIsRejectedBeforeTheDecoderRuns() {
        let decoder = CountingDecoder()
        let out = PastedImages.stage(from: FakePasteboard(other: Data(count: AttachmentLimits.fileBytes + 1)),
                                     into: root, downsample: decoder.callAsFunction)
        guard case .failure(.tooLarge) = out[0].result else { Issue.record("expected tooLarge"); return }
        #expect(decoder.calls == 0)
    }

    @Test func withNoRawFormShortFallbackBytesAreDownsampledToAPng() throws {
        let decoder = CountingDecoder()
        decoder.output = Self.pngHeader
        let out = PastedImages.stage(from: FakePasteboard(other: Data("webp-ish".utf8)), into: root, downsample: decoder.callAsFunction)
        #expect(decoder.calls == 1)
        #expect(out[0].name == "Pasted Image.png")
        #expect(try Data(contentsOf: out[0].result.get().url) == Self.pngHeader)
    }

    @Test func theImageIODownsamplerBoundsTheLongestSide() throws {
        let renderer = CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let dest = NSMutableData()
        let d = CGImageDestinationCreateWithData(dest, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, renderer.makeImage()!, nil); CGImageDestinationFinalize(d)
        let png = try #require(ImageIODownsampler.png(dest as Data, maxPixelSize: 100))
        let src = CGImageSourceCreateWithData(png as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 100)
        #expect(ImageIODownsampler.png(Data("junk".utf8), maxPixelSize: 100) == nil)
    }
}
