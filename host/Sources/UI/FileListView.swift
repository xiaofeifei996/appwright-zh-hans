import EditRunKit
import SwiftUI

/// Horizontal file tabs over the editor. Tap to open; long-press to rename or delete; + adds.
struct FileListView: View {
    let files: [String]
    let selected: String?
    let issueCounts: [String: Diagnostic.Severity]
    /// Number of non-Swift assets; the Assets chip is hidden at zero.
    var assetCount = 0
    var onShowAssets: () -> Void = {}
    let onSelect: (String) -> Void
    let onAdd: () -> Void
    let onRename: (String) -> Void
    let onDelete: (String) -> Void
    /// Drag-reorder: the first file was dropped on the second.
    let onMove: (String, String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(files, id: \.self) { file in
                        FileTab(name: file, isSelected: file == selected, issue: issueCounts[file]) { onSelect(file) }
                            .id(file)
                            .draggable(file)
                            .dropDestination(for: String.self) { dropped, _ in
                                guard let dragged = dropped.first, files.contains(dragged) else { return false }
                                onMove(dragged, file)
                                return true
                            }
                            .contextMenu {
                                Button("Rename…", systemImage: "pencil") { onRename(file) }
                                Button("Delete", systemImage: "trash", role: .destructive) { onDelete(file) }
                                    .disabled(files.count <= 1)
                            }
                    }
                    if assetCount > 0 {
                        AssetsChip(count: assetCount, action: onShowAssets)
                    }
                    Button(action: onAdd) {
                        Image(systemName: "plus")
                            .font(.footnote.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Add file")
                }
                .padding(.horizontal, 12)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .onChange(of: selected) { _, file in
                guard let file else { return }
                withAnimation { proxy.scrollTo(file, anchor: .center) }
            }
        }
    }
}

private struct FileTab: View {
    let name: String
    let isSelected: Bool
    let issue: Diagnostic.Severity?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "swift")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(name)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                if let issue {
                    Circle().fill(issue.color).frame(width: 6, height: 6)
                        .accessibilityLabel(issue == .error ? "has errors" : "has warnings")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background {
                Capsule().fill(isSelected ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear))
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Opens the project's assets. Sits after the Swift file tabs and only appears once there are assets.
private struct AssetsChip: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.teal)
                Text("Assets")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("\(count)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.fill.tertiary, in: Capsule())
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background { Capsule().strokeBorder(.quaternary) }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Assets, \(count) \(count == 1 ? "file" : "files")")
    }
}
