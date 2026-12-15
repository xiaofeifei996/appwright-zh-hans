import EditRunKit
import PhotosUI
import SwiftUI
import UIKit

/// A menu with Photos and Files that opens the matching system picker. Photos needs no permission: the picker runs
/// out of process and hands over only what the user chooses. Any file type may be picked; a type the agent can't use
/// is refused later, on its own chip, with a reason.
struct AttachmentSourceMenu<Label: View>: View {
    let maxSelection: Int
    let onPhotos: ([PhotosPickerItem]) async -> Void
    let onFiles: ([URL]) async -> Void
    /// Offered as "Paste Image" while the pasteboard holds one; the field's own Paste does the same.
    var onPaste: (() async -> Void)?
    @ViewBuilder let label: () -> Label

    @State private var isShowingPhotos = false
    @State private var isShowingFiles = false
    @State private var photoItems: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { isShowingPhotos = true }
            Button("Files", systemImage: "folder") { isShowingFiles = true }
            if let onPaste, UIPasteboard.general.hasImages {
                Button("Paste Image", systemImage: "doc.on.clipboard") { Task { await onPaste() } }
            }
        } label: {
            label()
        }
        .photosPicker(isPresented: $isShowingPhotos, selection: $photoItems, maxSelectionCount: max(maxSelection, 1),
                      matching: .images)
        .copyingFileImporter(isPresented: $isShowingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                await onFiles(urls)
                // The picker's copies are staged (copied again) by now; don't leave a second one in tmp.
                urls.forEach { PickedCopy.discard($0) }
            }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await onPhotos(items) }
        }
    }
}

/// The paperclip at the left of the chat's text field.
struct AttachmentPaperclip: View {
    let composer: AttachmentComposer

    var body: some View {
        AttachmentSourceMenu(maxSelection: AttachmentLimits.maxPerMessage - composer.draft.readyFiles.count,
                             onPhotos: { await composer.add(photos: $0) }, onFiles: { await composer.add(files: $0) },
                             onPaste: { await composer.add(pasted: SystemPasteboard()) }) {
            Image(systemName: "paperclip")
                .font(.title3)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(!composer.canAddMore)
        .accessibilityLabel("Attach")
    }
}

/// The chips above the text field: a thumbnail, the file's name and size (or why it was refused), and a remove button.
struct AttachmentChips: View {
    let composer: AttachmentComposer
    /// Floating over scrolling content (the chat bar): the chips sit on a material so the history never shows through.
    var floating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let ready = composer.draft.chips.filter { $0.staged != nil }
            if !ready.isEmpty || composer.draft.isStaging {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ready) { chip in AttachmentChip(chip: chip) { composer.remove(chip.id) } }
                        if composer.draft.isStaging { ProgressView().frame(width: 44, height: 44) }
                    }
                    .padding(.horizontal, 2)
                }
            }
            // A refused file gets a full-width row, so its reason is always readable.
            ForEach(composer.draft.chips.filter { $0.staged == nil }) { chip in
                AttachmentChip(chip: chip) { composer.remove(chip.id) }
            }
            if composer.showsNotice {
                Text(AttachmentDraft.noticeText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(floating ? 8 : 0)
        .background { if floating { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.regularMaterial) } }
    }
}

private struct AttachmentChip: View {
    let chip: AttachmentDraft.Chip
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            thumbnail
            VStack(alignment: .leading, spacing: 1) {
                Text(chip.name).font(.footnote.weight(.medium)).lineLimit(1).truncationMode(.middle)
                if let reason = chip.reason {
                    Text(reason).font(.caption2).foregroundStyle(.red).lineLimit(2)
                } else if let file = chip.staged {
                    Text(AssetSize.label(file.bytes)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: chip.reason == nil ? 170 : .infinity, alignment: .leading)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    .frame(minWidth: 32, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(chip.name)")
        }
        // The tile is fixed-size chrome next to a 44 pt thumbnail: past xxxLarge its text would outgrow the bar.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.leading, 6)
        .padding(.vertical, 4)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if chip.reason != nil {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.red.opacity(0.6), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var thumbnail: some View {
        if let file = chip.staged {
            AssetThumbnail(kind: file.kind, url: file.url, bytes: file.bytes)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary)
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            .frame(width: AssetThumbnail.side, height: AssetThumbnail.side)
            .accessibilityHidden(true)
        }
    }
}
