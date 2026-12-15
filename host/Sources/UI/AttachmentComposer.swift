import EditRunKit
import Foundation
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// An image the Photos picker handed over as a file, copied out of the picker's own temp folder so it outlives it.
struct PickedImageFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let ext = received.file.pathExtension.isEmpty ? "jpg" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedImageFile(url: copy)
        }
    }
}

/// Copies picked files into a staging folder, checking each one's type, size and first bytes on the way.
/// Used by the chat composer, the new-app prompt and the Assets sheet's Add button.
struct AttachmentStager {
    typealias Staged = (name: String, result: Result<StagedAttachment, AttachmentReject>)

    let directory: URL

    /// Files from the Files picker. Each is copied inside its security scope, which is closed right after.
    func stage(files urls: [URL]) async -> [Staged] {
        var out: [Staged] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            let name = url.lastPathComponent
            let directory = directory
            let result = await Task.detached { ProjectAttachmentStore.stage(from: url, originalName: name, into: directory) }.value
            if scoped { url.stopAccessingSecurityScopedResource() }
            out.append((name, result))
        }
        return out
    }

    /// Photos from the Photos picker, named `Photo-1.heic` and so on from the type the library gave.
    func stage(photos items: [PhotosPickerItem], firstNumber: Int) async -> [Staged] {
        var out: [Staged] = []
        for (offset, item) in items.enumerated() {
            let base = "Photo-\(firstNumber + offset)"
            guard let picked = try? await item.loadTransferable(type: PickedImageFile.self) else {
                out.append((base, .failure(.unreadable)))
                continue
            }
            let name = "\(base).\(picked.url.pathExtension)"
            let directory = directory
            let result = await Task.detached {
                ProjectAttachmentStore.stage(from: picked.url, originalName: name, into: directory)
            }.value
            try? FileManager.default.removeItem(at: picked.url)
            out.append((name, result))
        }
        return out
    }
}

/// The files being attached to the message in the composer: their chips, their staged copies, and the one-time caption.
@MainActor @Observable
final class AttachmentComposer {
    private(set) var draft = AttachmentDraft()
    @ObservationIgnored let notice: any AttachmentNoticeStoring
    @ObservationIgnored private let stager: AttachmentStager
    @ObservationIgnored private var photoCount = 0

    init(notice: any AttachmentNoticeStoring = UserDefaultsAttachmentNotice(),
         stagingRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-staging")) {
        self.notice = notice
        stager = AttachmentStager(directory: stagingRoot.appendingPathComponent(UUID().uuidString))
    }

    var showsNotice: Bool { draft.showsNotice(notice) }
    var canAddMore: Bool { draft.readyFiles.count < AttachmentLimits.maxPerMessage }
    var isEmpty: Bool { draft.isEmpty }
    /// False while picked files are still being copied in: a send then would leave them behind.
    func canSend(text: String) -> Bool { draft.canSend(text: text) }

    func add(files urls: [URL]) async {
        draft.beginStaging(urls.count)
        let staged = await stager.stage(files: urls)
        draft.finishStaging(urls.count)
        staged.forEach { draft.add(name: $0.name, $0.result) }
    }

    func add(photos items: [PhotosPickerItem]) async {
        draft.beginStaging(items.count)
        let first = photoCount + 1
        photoCount += items.count
        let staged = await stager.stage(photos: items, firstNumber: first)
        draft.finishStaging(items.count)
        staged.forEach { draft.add(name: $0.name, $0.result) }
    }

    /// Pasted images (⌘V or the Paste Image item) join the draft under the same rules as a picked file.
    func add(pasted pasteboard: any PasteboardImageReading) async {
        guard pasteboard.hasImages else { return }
        draft.beginStaging(1)
        let directory = stager.directory
        let staged = await Task.detached { PastedImages.stage(from: pasteboard, into: directory) }.value
        draft.finishStaging(1)
        staged.forEach { draft.add(name: $0.name, $0.result) }
    }

    func remove(_ id: UUID) {
        guard let url = draft.remove(id)?.stagedURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    var stagingDirectory: URL { stager.directory }

    /// Adds results that were already staged (the screenshot demo).
    func add(staged: [AttachmentStager.Staged]) {
        staged.forEach { draft.add(name: $0.name, $0.result) }
    }

    /// The files a send carries, in order.
    var readyFiles: [StagedAttachment] { draft.readyFiles }

    /// After a send that took the files: the caption has done its job, and the staging folder goes.
    func sent() {
        draft.markNoticeSeen(notice)
        discard()
    }

    /// The composer is closing, or a send finished: drops every chip and deletes the staging folder.
    func discard() {
        draft = AttachmentDraft()
        try? FileManager.default.removeItem(at: stager.directory)
    }
}


/// The system pasteboard as `PastedImages` reads it: image files, else the original PNG/JPEG/HEIC bytes (never decoded).
struct SystemPasteboard: PasteboardImageReading, @unchecked Sendable {
    private static let rawTypes: [(type: UTType, ext: String)] = [(.png, "png"), (.jpeg, "jpg"), (.heic, "heic")]

    var hasImages: Bool { UIPasteboard.general.hasImages }

    func imageFileURLs() -> [URL] {
        (UIPasteboard.general.urls ?? []).filter { $0.isFileURL && UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
    }

    func rawImage() -> RawPastedImage? {
        for (type, ext) in Self.rawTypes {
            if let data = UIPasteboard.general.data(forPasteboardType: type.identifier) { return RawPastedImage(data: data, fileExtension: ext) }
        }
        return nil
    }

    /// Any other image type on the pasteboard, as its encoded bytes.
    func otherImageData() -> Data? {
        UIPasteboard.general.types.lazy
            .compactMap { UTType($0) }.filter { $0.conforms(to: .image) }
            .compactMap { UIPasteboard.general.data(forPasteboardType: $0.identifier) }.first
    }
}

/// An image handed over by the text field's Paste, with the bytes and type it arrived in.
struct PastedImagePayload: Transferable {
    let image: RawPastedImage?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .png) { PastedImagePayload(image: RawPastedImage(data: $0, fileExtension: "png")) }
        DataRepresentation(importedContentType: .jpeg) { PastedImagePayload(image: RawPastedImage(data: $0, fileExtension: "jpg")) }
        DataRepresentation(importedContentType: .heic) { PastedImagePayload(image: RawPastedImage(data: $0, fileExtension: "heic")) }
    }
}

/// An image already read from the paste destination (which hands over data, not the pasteboard).
struct PastedRawImage: PasteboardImageReading {
    let image: RawPastedImage
    var hasImages: Bool { true }
    func imageFileURLs() -> [URL] { [] }
    func rawImage() -> RawPastedImage? { image }
    func otherImageData() -> Data? { nil }
}

extension View {
    /// Pasting an image into this view adds an attachment chip; text still pastes as text. SwiftUI's paste destination
    /// needs iOS 27; earlier systems paste images through the paperclip menu's "Paste Image" item.
    @ViewBuilder
    func pasteImagesAsAttachments(into composer: AttachmentComposer, isEnabled: Bool = true) -> some View {
        if #available(iOS 27.0, *) {
            pasteDestination(for: PastedImagePayload.self) { payloads in
                for image in payloads.compactMap(\.image) { Task { await composer.add(pasted: PastedRawImage(image: image)) } }
            } validator: { payloads in
                isEnabled ? payloads.filter { $0.image != nil } : []
            }
        } else {
            self
        }
    }
}
