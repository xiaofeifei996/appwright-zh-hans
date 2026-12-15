import EditRunKit
import SwiftUI

/// The files sent with a request, under its prompt: a thumbnail (a kind symbol once the file is gone) and the name.
struct AgentAttachmentRow: View {
    let attachments: [AttachmentRef]
    let directory: URL

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(attachments.enumerated()), id: \.offset) { _, file in
                        HStack(spacing: 8) {
                            AssetThumbnail(kind: file.kind, url: directory.appendingPathComponent(file.name), bytes: file.bytes)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.name).font(.footnote.weight(.medium)).lineLimit(1).truncationMode(.middle)
                                Text(AssetSize.label(file.bytes)).font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: 160, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}
