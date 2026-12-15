import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The original bytes of a pasted image and the file extension that matches them.
public struct RawPastedImage: Equatable, Sendable {
    public let data: Data
    public let fileExtension: String
    public init(data: Data, fileExtension: String) { self.data = data; self.fileExtension = fileExtension }
}

/// What the paste path needs from the system pasteboard, so the logic runs in tests without UIKit.
public protocol PasteboardImageReading {
    var hasImages: Bool { get }
    /// Image files on the pasteboard (a copied file), in order.
    func imageFileURLs() -> [URL]
    /// The image's original bytes in PNG, else JPEG, else HEIC: never decoded or re-encoded.
    func rawImage() -> RawPastedImage?
    /// Bytes of an image in some other format, still encoded. Only used when there is no raw representation.
    func otherImageData() -> Data?
}

/// Turns pasted images into staged attachments under the same rules as a picked file: type, size and content checks.
/// Original bytes are staged as they are; only an image with no PNG/JPEG/HEIC form is decoded, downsampled.
public enum PastedImages {
    public static let baseName = "Pasted Image"
    public static let defaultName = "\(baseName).png"
    /// The longest side of a fallback re-encode, bounding its memory however large the source is.
    public static let fallbackMaxPixelSize = 4096

    public typealias Staged = (name: String, result: Result<StagedAttachment, AttachmentReject>)
    /// Decodes bounded: encoded bytes and a longest-side limit in, PNG bytes out.
    public typealias Downsampler = (Data, Int) -> Data?

    /// Stages what the pasteboard holds. Empty when it holds no image, so a text paste is left alone.
    /// At most `limit` items are staged: more than the message can take would only become rejected chips.
    public static func stage(from pasteboard: any PasteboardImageReading, into staging: URL,
                             limit: Int = AttachmentLimits.maxPerMessage,
                             downsample: Downsampler = ImageIODownsampler.png) -> [Staged] {
        guard pasteboard.hasImages, limit > 0 else { return [] }
        let files = pasteboard.imageFileURLs()
        if !files.isEmpty {
            return files.prefix(limit).map { url in
                let name = url.lastPathComponent
                return (name, ProjectAttachmentStore.stage(from: url, originalName: name, into: staging))
            }
        }
        if let raw = pasteboard.rawImage() {
            return [stageBytes(raw.data, fileExtension: raw.fileExtension, into: staging)]
        }
        guard let other = pasteboard.otherImageData() else { return [(defaultName, .failure(.unreadable))] }
        // Size is judged on the encoded bytes, before any decode.
        guard other.count <= AttachmentLimits.fileBytes else { return [(defaultName, .failure(.tooLarge(other.count)))] }
        guard let png = downsample(other, fallbackMaxPixelSize) else { return [(defaultName, .failure(.unreadable))] }
        return [stageBytes(png, fileExtension: "png", into: staging)]
    }

    private static func stageBytes(_ data: Data, fileExtension: String, into staging: URL) -> Staged {
        let name = "\(baseName).\(fileExtension)"
        guard data.count <= AttachmentLimits.fileBytes else { return (name, .failure(.tooLarge(data.count))) }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
        defer { try? fm.removeItem(at: temp) }
        do { try data.write(to: temp) } catch { return (name, .failure(.unreadable)) }
        return (name, ProjectAttachmentStore.stage(from: temp, originalName: name, into: staging))
    }
}

/// ImageIO downsampling to PNG: the image is never decoded at full size.
public enum ImageIODownsampler {
    public static func png(_ data: Data, maxPixelSize: Int) -> Data? {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, noCache), CGImageSourceGetCount(source) > 0 else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: false,
                       kCGImageSourceThumbnailMaxPixelSize: maxPixelSize] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
